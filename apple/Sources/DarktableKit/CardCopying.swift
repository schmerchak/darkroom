import Darwin
import Foundation
import Observation
import Synchronization

/// how cards are copied, kept beside the library
public struct CardSettings: Codable, Equatable, Sendable {
  public var folder: String
  public var organize = CardOrganize.byDate
  public var backsUp = false
  public var backupFolder: String?

  public init(folder: String = URL.picturesDirectory.path) { self.folder = folder }

  private static func file(_ directory: URL) -> URL { directory.appending(path: "card-copy.json") }

  public init(in directory: URL) {
    let saved = (try? Data(contentsOf: Self.file(directory))).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    self = saved ?? CardSettings()
  }

  public func save(in directory: URL) {
    try? JSONEncoder().encode(self).write(to: Self.file(directory), options: .atomic)
  }
}

/// photos on a card that are to be copied, or added where they are: what the
/// sheet asks
@MainActor @Observable
public final class CardOffer: Identifiable {
  /// what is on the cards, as it was chosen
  public nonisolated let urls: [URL]
  public nonisolated let cards: [Card]
  public var settings: CardSettings {
    didSet {
      guard settings != oldValue else { return }
      settings.save(in: directory)
      check()
    }
  }

  public enum Trouble: Equatable, Sendable {
    /// a folder that is not there: a drive that is not connected
    case missing
    case notWritable
    case onCard
    /// the backup's: it is where the photos go already
    case sameFolder
    case noRoom(CardRoom)
  }

  /// nil until the card is read
  public private(set) var files: CardFiles?
  /// of how many photos the date is read
  public private(set) var reading = (done: 0, count: 0)
  public private(set) var trouble: Trouble?
  public private(set) var backupTrouble: Trouble?
  /// the backup is on the disk that has the copy
  public private(set) var isBackupOnSameDisk = false
  public private(set) var isCardGone = false
  /// the folders are looked at
  public private(set) var isChecking = false

  @ObservationIgnored private let directory: URL
  @ObservationIgnored private let time: @Sendable (String) -> String?
  @ObservationIgnored private var checks = 0
  @ObservationIgnored private let isOver = Mutex(false)
  private static let queue = DispatchQueue(label: "card-offer", qos: .userInitiated)

  /// - directory: where the settings are kept
  public init(_ urls: [URL], on cards: [Card], settingsIn directory: URL,
              time: @escaping @Sendable (String) -> String? = PhotoLibrary.captureTime) {
    (self.urls, self.cards, self.directory, self.time) = (urls, cards, directory, time)
    settings = CardSettings(in: directory)
    check()
  }

  public var name: String { cards.map(\.name).formatted(.list(type: .and)) }
  public var canCopy: Bool {
    guard let files, !files.groups.isEmpty, trouble == nil, !isCardGone, !isChecking else { return false }
    // whoever wants a backup, and has not said where, is not to get none
    if settings.backsUp { return settings.backupFolder != nil && backupTrouble != .sameFolder && backupTrouble != .onCard }
    return true
  }
  public var backup: String? { settings.backsUp ? settings.backupFolder : nil }

  /// reads the card. once
  public func read() async {
    let (urls, time) = (urls, time)
    let files = await withCheckedContinuation { (done: CheckedContinuation<CardFiles, Never>) in
      Self.queue.async { [self] in
        var last = ContinuousClock.now
        done.resume(returning: CardFiles(in: urls, isCanceled: { isOver.withLock { $0 } }, time: time) { count, of in
          guard .now - last > .milliseconds(100) else { return }
          last = .now
          DispatchQueue.main.async { MainActor.assumeIsolated { self.reading = (count, of) } }
        })
      }
    }
    guard !isOver.withLock({ $0 }) else { return }
    self.files = files
    check()
  }

  /// the sheet is closed
  public func close() { isOver.withLock { $0 = true } }

  /// looks at the disks again: a setting changed, or a drive came or went
  public func check() {
    checks += 1
    isChecking = true
    let (check, settings, backup, files, cards) = (checks, settings, backup, files, cards)
    DispatchQueue.global(qos: .userInitiated).async {
      let found = Self.look(settings, backup, files, cards)
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard check == self.checks else { return }
          (self.trouble, self.backupTrouble, self.isBackupOnSameDisk, self.isCardGone) = found
          self.isChecking = false
        }
      }
    }
  }

  private nonisolated static func look(_ settings: CardSettings, _ backup: String?, _ files: CardFiles?,
                                       _ cards: [Card]) -> (Trouble?, Trouble?, Bool, Bool) {
    let disk = MacDisk()
    func facts(_ path: String) -> FileFacts? { PhotoFiles.realPath(path).flatMap { try? disk.facts($0) } }
    let roots = cards.map { facts($0.root) }
    func trouble(_ path: String) -> Trouble? {
      guard let there = facts(path), !there.isFile else { return .missing }
      if roots.contains(where: { $0?.volume == there.volume }) { return .onCard }
      return Darwin.access(path, W_OK) == 0 ? nil : .notWritable
    }
    var first = trouble(settings.folder), second = backup.flatMap(trouble)
    let (mac, other) = (facts(settings.folder), backup.flatMap(facts))
    if second == nil, let mac, let other, mac.volume == other.volume, mac.file == other.file { second = .sameFolder }
    let isOneDisk = second == nil && mac != nil && other?.volume == mac?.volume
    if let files {
      let need = CardRoom.needed(for: files.groups, by: settings.organize, in: settings.folder)
      if first == nil, let free = CardRoom.free(at: settings.folder), need > free { first = .noRoom(CardRoom(needed: need, free: free)) }
      if second == nil, let backup, let free = CardRoom.free(at: backup) {
        let need = CardRoom.needed(for: files.groups, by: settings.organize, in: backup) + (isOneDisk ? need : 0)
        if need > free { second = .noRoom(CardRoom(needed: need, free: free)) }
      }
    }
    return (first, second, isOneDisk, roots.contains(nil))
  }
}

/// copies a card on a worker, and adds the photos to the library as they come
@MainActor @Observable
public final class CardCopying {
  public enum Phase: Equatable, Sendable {
    case idle
    /// files, and how much of the bytes
    case running(done: Int, count: Int, fraction: Double)
    /// it stays until it is closed: it says whether the card can go
    case finished(CardReport, card: String)
  }

  public private(set) var phase = Phase.idle
  public var isRunning: Bool { if case .running = phase { true } else { false } }
  /// the card being copied from; nil once the copy was asked to stop
  public private(set) var copyingFrom: String?

  /// photos are in the library, some at a time
  @ObservationIgnored public var onAdded: (() -> Void)?
  @ObservationIgnored public var onFinished: ((CardReport) -> Void)?

  private struct State {
    var isCanceled = false
    var progress = CardCopy.Progress()
    var hasAdded = false
  }
  private final class Run: Sendable { let state = Mutex(State()) }
  @ObservationIgnored private var run: Run?
  @ObservationIgnored private var worker: Task<Void, Never>?
  @ObservationIgnored private let add: @Sendable (String) -> AddOutcome
  @ObservationIgnored private let disk: any CopyDisk
  /// the canvas's work goes first
  private static let queue = DispatchQueue(label: "card-copying", qos: .utility)

  public convenience init() { self.init(disk: MacDisk(), add: PhotoLibrary.add) }
  init(disk: any CopyDisk, add: @escaping @Sendable (String) -> AddOutcome) { (self.disk, self.add) = (disk, add) }

  /// one at a time: false while another runs
  @discardableResult public func copy(_ files: CardFiles, by settings: CardSettings, card: String) -> Bool {
    guard !isRunning, !files.groups.isEmpty else { return false }
    let run = Run(), size = max(files.size, 1), count = files.files
    self.run = run
    phase = .running(done: 0, count: count, fraction: 0)
    copyingFrom = card
    // the Mac does not fall asleep over it
    let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Copying photos")
    worker = Task {
      let report = await withCheckedContinuation { (done: CheckedContinuation<CardReport, Never>) in
        Self.queue.async { [add, disk] in
          done.resume(returning: Self.work(run, files, settings, disk, add) { [weak self] in self?.tell(run, count, size) })
        }
      }
      ProcessInfo.processInfo.endActivity(activity)
      self.run = nil
      copyingFrom = nil
      phase = .finished(report, card: card)
      onFinished?(report)
    }
    return true
  }

  /// what was copied stays
  public func cancel() {
    run?.state.withLock { $0.isCanceled = true }
    copyingFrom = nil
  }

  /// once nothing is being copied
  public func finished() async { await worker?.value }

  public func dismissNote() { if !isRunning { phase = .idle } }

  private nonisolated static func work(_ run: Run, _ files: CardFiles, _ settings: CardSettings, _ disk: any CopyDisk,
                                       _ add: @escaping @Sendable (String) -> AddOutcome, tell: @escaping @MainActor @Sendable () -> Void) -> CardReport {
    let last = Mutex(ContinuousClock.now), began = Date.now
    var copy = CardCopy(disk: disk)
    copy.isCanceled = { run.state.withLock { $0.isCanceled } }
    copy.progress = { progress in
      run.state.withLock { $0.progress = progress }
      // a count no one could read would only keep the main thread busy
      let isTime = last.withLock { last in
        guard .now - last > .milliseconds(100) else { return false }
        last = .now
        return true
      }
      if isTime { DispatchQueue.main.async { MainActor.assumeIsolated(tell) } }
    }
    copy.arrived = { paths in
      var report = AddReport()
      for path in paths { report.note(autoreleasepool { add(path) }, of: path) }
      run.state.withLock { $0.hasAdded = true }
      return report
    }
    var report = copy.run(files.groups, by: settings.organize, to: settings.folder,
                          backup: settings.backsUp ? settings.backupFolder : nil)
    report.others = files.others
    // what is in them is not known
    report.failures += files.closed.map { FileFailure(path: $0, reason: "It can’t be opened.") }
    (report.library.began, report.library.ended) = (began, .now)
    return report
  }

  private func tell(_ run: Run, _ count: Int, _ size: Int64) {
    guard run === self.run else { return }
    let (progress, hasAdded) = run.state.withLock { s in
      defer { s.hasAdded = false }
      return (s.progress, s.hasAdded)
    }
    phase = .running(done: progress.files, count: count, fraction: min(Double(progress.bytes) / Double(size), 1))
    if hasAdded { onAdded?() }
  }
}

extension CardReport {
  /// whether the card can go, and what is missing: what has to be read first
  public func headline(card: String) -> String {
    let only = files - copied - skipped
    let kept = only > 0 ? " \(Self.files(only)) \(only == 1 ? "is" : "are") only on the card." : ""
    switch stop {
    case .canceled: return "Canceled.\(kept)"
    case .cardGone: return "“\(card)” was removed before everything was copied.\(kept)"
    case .diskGone: return "The disk the photos go to was removed.\(kept)"
    case .diskFull: return "The disk the photos go to is full.\(kept)"
    case nil: break
    }
    guard isSafeToEject else {
      if only > 0 { return "Not everything was copied.\(kept)" }
      return isOnDisk ? "Part of the card couldn’t be read. Keep it as it is."
        : "The disk didn’t confirm that everything is written. Keep the card as it is."
    }
    let safe = "All photos are copied and checked. Safe to eject “\(card)”"
    guard notBackedUp > 0 else { return safe + "." }
    return "\(safe), but \(Self.files(notBackedUp)) \(notBackedUp == 1 ? "is" : "are") NOT backed up."
  }

  /// the counts, and what else there is to know: a sentence each
  public var details: [String] {
    var lines: [String] = []
    var counts = ["\(Self.files(copied)) copied"]
    if hasBackup { counts.append("\((backedUp + backupSkipped).formatted()) backed up") }
    if skipped > 0 { counts.append("\(skipped.formatted()) already there") }
    if !failures.isEmpty { counts.append("\(failures.count.formatted()) failed") }
    lines.append(counts.joined(separator: ", ") + ".")
    if hasBackup, !isSafeToEject, notBackedUp > 0 {
      lines.append("\(Self.files(notBackedUp)) \(notBackedUp == 1 ? "is" : "are") NOT backed up.")
    }
    switch backupTrouble {
    case .gone: lines.append("The backup drive was not connected, or was removed.")
    case .full: lines.append("The backup drive is full.")
    case .sameFolder: lines.append("The backup folder is the one the photos were copied to.")
    case nil: if hasBackup, !isBackupOnDisk { lines.append("The backup drive didn’t confirm that everything is written.") }
    }
    if undated > 0 { lines.append("\(undated == 1 ? "1 photo has" : "\(undated.formatted()) photos have") no capture date: the file’s date was used.") }
    if others > 0 { lines.append("\(others == 1 ? "1 other file, such as a video, was" : "\(others.formatted()) other files, such as videos, were") not copied.") }
    if !library.failures.isEmpty { lines.append("\(Self.files(library.failures.count)) couldn’t be added to the library.") }
    return lines
  }

  /// all that did not go as asked, by file
  public var problems: [FileFailure] {
    failures + backupFailures.map { FileFailure(path: $0.path, reason: "Not backed up. \($0.reason)") }
      + library.failures.map { FileFailure(path: $0.path, reason: "Not in the library. \($0.reason)") }
  }

  private static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count.formatted()) files" }
}
