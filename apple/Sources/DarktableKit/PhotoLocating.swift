import Foundation
import Observation

/// gives missing photos the files the user finds for them, and those of the
/// same folder with them: on a worker, one after another, with undo
@MainActor @Observable
public final class PhotoLocating {
  public static let title = "Locate…"
  static let undoName = "Locate"

  /// a file the user chose that does not look like the photo's
  public struct Doubt: Equatable, Sendable {
    public let photo: Int
    public let file: String
    public let name: String, fileName: String
    /// by the cameras' clocks, as if they were in Greenwich
    public let taken: Date?, fileTaken: Date?
  }
  public struct Report: Sendable {
    public let located: [RelocatedPhoto]
    /// those of the folder that are still missing
    public let missing: Int
    public let failure: String?
    /// the user chose a folder
    public let isFolder: Bool
    /// what undo or redo could not do, each by its file
    public var failures: [FileFailure] = []
    /// an undo that can be asked for again
    public var again: Step?
  }

  public var isRunning: Bool { line.isRunning }
  @ObservationIgnored public weak var undoManager: UndoManager?
  /// a photo of this file may be open, and is to be left
  @ObservationIgnored public var prepare: ((_ files: [String]) async -> Void)?
  /// follows prepare() in any case: without photos if none got a file
  @ObservationIgnored public var onChange: ((_ photos: [RelocatedPhoto], _ isBack: Bool) async -> Void)?
  /// it takes longer than about a second
  @ObservationIgnored public var onWorking: (() -> Void)?
  @ObservationIgnored public var onFinished: ((Report) -> Void)?
  /// photos are missing whose files are there: use() or separate() is the answer
  @ObservationIgnored public var onUnclear: ((UnclearQuestion, Step) -> Void)?

  /// photos that got their files at once
  @MainActor @Observable public final class Step {
    var photos: [RelocatedPhoto]
    /// those whose file may be another picture
    var others: Set<Int>
    /// those that have their files by it now, in the order they got them
    var located: [RelocatedPhoto]
    /// the sidebar's rows that went along: as they were, and are
    var rows: [SavedFolders.Followed] = []
    /// what kept the files from being added
    var notes: [String: FolderNote] = [:]
    public internal(set) var isUndone = false
    /// some could not go back, and may another time
    public internal(set) var isStuck = false
    /// those that are missing, and whose files are there
    var unclear: [UnclearPhoto] = []
    var isAnswered = false
    /// the user has not said what the files are
    public var isUnclear: Bool { isUndone && !isAnswered && !unclear.isEmpty }
    /// how often it was asked about: only the last question can be answered
    public internal(set) var asked = 0

    init(_ photos: [RelocatedPhoto], other: Int? = nil) { (self.photos, others, located) = (photos, other.map { [$0] } ?? [], photos) }
    /// as if undone
    init(unclear: [UnclearPhoto]) { (photos, others, located, self.unclear, isUndone) = ([], [], [], unclear, true) }
  }
  /// the undo manager does not keep them
  @ObservationIgnored private var steps: [Step] = []
  @ObservationIgnored private let line = SerialWork()
  @ObservationIgnored private let saved: SavedFolders
  private static let queue = DispatchQueue(label: "photo-locating", qos: .userInitiated)

  public init(_ saved: SavedFolders) { self.saved = saved }

  /// what speaks against a file the user chose; nil: it is the photo's
  public nonisolated static func doubt(_ photo: Int, _ url: URL) async -> Doubt? {
    await queue.run {
      guard !PhotoRelocation.isFile(url.path, of: photo) else { return nil }
      let old = PhotoLibrary.path(of: photo) ?? "", name = (old as NSString).lastPathComponent
      let taken = PhotoLibrary.recordedTime(of: photo), other = PhotoLibrary.captureTime(of: url.path)
      // neither is known to be another: a scan, say
      if other == nil, name.lowercased() == url.lastPathComponent.lowercased() { return nil }
      return Doubt(photo: photo, file: url.path, name: name, fileName: url.lastPathComponent, taken: taken, fileTaken: other.flatMap(PhotoLibrary.date))
    }
  }

  /// - isOther: the user was told of the doubt
  public func locate(_ photo: Int, at url: URL, isOther: Bool = false) {
    run(other: isOther ? photo : nil) {
      let one: RelocatedPhoto
      do throws(RemovalProblem) { one = try PhotoRelocation.locate(photo, at: url.path, isOther: isOther) } catch {
        return ([], 0, error.reason)
      }
      let from = (one.from as NSString).deletingLastPathComponent, to = (one.to as NSString).deletingLastPathComponent
      let (rest, missing) = Self.locateAll(from: from, to: to)
      return ([one] + rest, missing, nil)
    } files: { [url.path] }
  }

  /// a folder of the sidebar that was moved or renamed
  public func locate(folder: String, at url: URL) {
    run(isFolder: true) {
      let (all, missing) = Self.locateAll(from: folder, to: PhotoFiles.realPath(url.path) ?? url.path)
      return (all, missing, nil)
    } files: { [] }
  }

  private nonisolated static func locateAll(from: String, to: String) -> ([RelocatedPhoto], Int) {
    let library = MissingPhotos(isGone: { FileID($0) == nil }, isFile: { PhotoRelocation.isFile($0, of: $1) },
                                locate: { photo, path throws(RemovalProblem) in try PhotoRelocation.locate(photo, at: path) })
    func left() -> Int { Set(PhotoLibrary.files().map(\.path).filter { FolderKeys.isWithin($0, from) && FileID($0) == nil }).count }
    guard left() > 0 else { return ([], 0) }
    let matches = library.matches(among: PhotoFiles(in: [URL(filePath: to)]).paths, of: PhotoLibrary.files(), moved: (from, to))
    let all = matches.compactMap { match in autoreleasepool { try? library.locate(match.photo, match.file) } }
    return (all, left())
  }

  private func run(isFolder: Bool = false, other: Int? = nil, _ work: @escaping @Sendable () -> ([RelocatedPhoto], Int, String?),
                   files: @escaping @Sendable () -> [String]) {
    line.add { [self] in
      let telling = Task {
        try await Task.sleep(for: .seconds(1))
        onWorking?()
      }
      await prepare?(files())
      let ((located, missing, failure), notes) = await Self.queue.run { [saved] in
        let done = work()
        return (done, saved.join(done.0))
      }
      if !located.isEmpty {
        let step = Step(located, other: other)
        step.notes = notes
        await follow(step)
        steps.append(step)
        register(step) { $0.undo(step) }
      }
      await onChange?(located, false)
      telling.cancel()
      onFinished?(Report(located: located, missing: missing, failure: failure, isFolder: isFolder))
    }
  }

  /// photos that were found without being asked for. it is no step of the
  /// window's undo, whose redo it would end: `undo` is for a button
  public func found(_ located: [RelocatedPhoto]) -> Step {
    let step = Step(located)
    steps.append(step)
    line.add { [self] in
      await follow(step)
      await onChange?(located, false)
    }
    return step
  }

  private func follow(_ step: Step) async {
    let (located, rows) = (step.located, step.rows), id = ObjectIdentifier(step)
    step.rows = await Self.queue.run { [saved] in saved.follow(located, rows, by: id) }
  }

  /// again too, for what could not go back
  public func undo(_ step: Step) {
    guard !step.isUndone || step.isStuck else { return }
    (step.isUndone, step.isStuck) = (true, false)
    if undoManager?.isUndoing == true { register(step) { $0.redo(step) } }
    line.add { [self] in
      let (located, rows, notes, others) = (step.located, step.rows, step.notes, step.others)
      guard !located.isEmpty else { return }
      await prepare?(located.map(\.to))
      let (left, failures, canHelp, unclear) = await Self.queue.run { [saved] in
        var back: [RelocatedPhoto] = [], left: [RelocatedPhoto] = [], failures: [FileFailure] = []
        // the last first: each finds the library as it left it
        for one in located.reversed() {
          do throws(RemovalProblem) {
            try PhotoRelocation.undo(one)
            back.append(one)
          } catch {
            left.insert(one, at: 0)
            failures.insert(FileFailure(path: one.to, reason: error.reason), at: 0)
          }
        }
        let unclear = back.filter { FileID($0.from) == nil && FileID($0.to) != nil }.map { UnclearPhoto(photo: $0.photo, from: $0.from, files: [$0.to]) }
        // before a look can see them
        _ = saved.tell(unclear)
        saved.keepApart(back, notes, others: others)
        saved.putBack(rows, for: back)
        // one that left the library will not go back
        return (left, failures, left.contains { PhotoLibrary.path(of: $0.now) != nil }, unclear)
      }
      step.located = left
      // redo may have been asked for meanwhile
      step.isStuck = canHelp && step.isUndone
      let these = Set(unclear.map(\.photo))
      step.unclear = step.unclear.filter { !these.contains($0.photo) } + unclear
      step.isAnswered = false
      await onChange?(located, true)
      tell(failures, of: located.count, "put back", again: canHelp ? step : nil)
      if step.isUndone, !unclear.isEmpty { await ask(step, isAgain: true) }
    }
  }

  /// missing photos a look found files of
  public func ask(_ photos: [UnclearPhoto]) {
    line.add { [self] in await ask(Step(unclear: photos), isAgain: false) }
  }

  private func ask(_ step: Step, isAgain: Bool) async {
    let photos = step.unclear, question = await Self.queue.run { UnclearQuestion(photos, isAgain: isAgain) }
    step.asked += 1
    onUnclear?(question, step)
  }

  /// the photos get the files, and have their edits still
  public func use(_ step: Step) {
    guard step.isUnclear else { return }
    if !steps.contains(where: { $0 === step }) { steps.append(step) }
    redo(step, chooses: true)
  }

  /// the files are other photos
  /// - add: as the user adds files by hand
  public func separate(_ step: Step, add: @escaping ([URL]) -> Void) {
    guard step.isUnclear else { return }
    step.isAnswered = true
    line.add { [self] in
      let unclear = step.unclear, files = await Self.queue.run { [saved] in saved.separate(unclear) }
      guard files.isEmpty else { return add(files.map { URL(filePath: $0) }) }
      onFinished?(Report(located: [], missing: 0, failure: unclear.count == 1 ? "The file is no longer there." : "The files are no longer there.", isFolder: false))
    }
  }

  /// - chooses: the files, of those that may be the photos'
  private func redo(_ step: Step, chooses: Bool = false) {
    (step.isUndone, step.isStuck) = (false, false)
    register(step) { $0.undo(step) }
    line.add { [self] in
      var lost: [FileFailure] = []
      if chooses {
        let unclear = step.unclear, these = Set(unclear.map(\.photo))
        let (chosen, others, failures) = await Self.queue.run { [saved] in saved.choose(unclear) }
        step.photos = step.photos.filter { !these.contains($0.photo) } + chosen
        step.others = step.others.subtracting(these).union(others)
        lost = failures
      }
      let there = Set(step.located.map(\.photo)), others = step.others
      let wanted = step.photos.filter { !there.contains($0.photo) }
      await prepare?(wanted.map(\.to))
      let (located, failures, notes) = await Self.queue.run { [saved] in
        var located: [RelocatedPhoto] = [], failures: [FileFailure] = []
        for one in wanted {
          do throws(RemovalProblem) {
            located.append(try PhotoRelocation.locate(one.photo, at: one.to, isOther: others.contains(one.photo)))
          } catch { failures.append(FileFailure(path: one.to, reason: error.reason)) }
        }
        return (located, failures, saved.join(located))
      }
      step.located += located
      step.notes.merge(notes) { $1 }
      await follow(step)
      // it did nothing, and undo would do nothing
      if step.located.isEmpty, line.waiting == 1 {
        undoManager?.forget(step)
        steps.removeAll { $0 === step }
        // it can be answered again
        step.isUndone = true
      }
      await onChange?(located, false)
      tell(lost + failures, of: wanted.count + lost.count, "found again")
      if chooses, lost.isEmpty, failures.isEmpty { onFinished?(Report(located: located, missing: 0, failure: nil, isFolder: located.count > 1)) }
    }
  }

  private func tell(_ failures: [FileFailure], of total: Int, _ what: String, again: Step? = nil) {
    guard let first = failures.first else { return }
    let summary = total == 1 ? "“\(first.name)” wasn’t \(what). \(first.reason)"
      : "\(failures.count.formatted()) of \(total.photos) \(failures.count == 1 ? "wasn’t" : "weren’t") \(what)."
    onFinished?(Report(located: [], missing: 0, failure: summary, isFolder: false, failures: total == 1 ? [] : failures, again: again))
  }

  private func register(_ step: Step, _ back: @escaping @MainActor (PhotoLocating) -> Void) {
    undoManager?.registerStep(Self.undoName, with: step) { [weak self] _ in if let self { back(self) } }
  }

  public func finished() async { await line.finished() }
}

extension PhotoLocating.Report {
  /// "“A.cr2” and 11 other photos were found. 3 are still missing."
  public var summary: String {
    if let failure { return failure }
    guard let first = located.first else { return "None of the missing photos were found there." }
    let name = "“\((first.to as NSString).lastPathComponent)”"
    let found = isFolder ? "\(located.count.photos) \(located.count == 1 ? "was" : "were") found."
      : located.count == 1 ? "\(name) was found."
      : "\(name) and \(located.count == 2 ? "1 other photo" : "\((located.count - 1).formatted()) other photos") were found."
    return missing == 0 ? found : "\(found) \(missing.formatted()) from the same folder \(missing == 1 ? "is" : "are") still missing."
  }
  public var isProblem: Bool { failure != nil || located.isEmpty }
}

extension SavedFolders {
  /// a row that went along with its photos: as it was, and is
  typealias Followed = (was: Place, now: Place)

  /// a row whose folder is gone and whose photos all are elsewhere goes along,
  /// if they lie there as they did. the photos have their files already
  /// - before: what went along when the step was done last. a row of those that
  ///   cannot go along again, as some of its photos stay, is there beside it
  /// - step: marks the rows it adds: undo takes no others
  func follow(_ located: [RelocatedPhoto], _ before: [Followed] = [], by step: ObjectIdentifier) -> [Followed] {
    let gone = change { $0.places }.filter { place in
      located.contains { FolderKeys.isWithin($0.from, place.path) } && MissingPhotos.isCertainlyGone(place.path)
    }
    guard !gone.isEmpty else { return [] }
    let left = PhotoLibrary.files().map(\.path), keys = FolderKeys()
    return gone.compactMap { place in
      guard !left.contains(where: { FolderKeys.isWithin($0, place.path) }) else {
        guard let row = before.first(where: { $0.was.path == place.path && $0.now.addedBy == step }),
              located.contains(where: { FolderKeys.isWithin($0.to, row.now.path) }) else { return nil }
        putBack(row.now)
        return row
      }
      // some may have been moved within it too
      let to = Set(located.filter { FolderKeys.isWithin($0.from, place.path) }.compactMap { one -> String? in
        let below = String(one.from.dropFirst(place.path.count))
        return one.to.hasSuffix(below) ? String(one.to.dropLast(below.count)) : nil
      })
      guard to.count == 1, let path = to.first, !path.isEmpty else { return nil }
      var now = Place(path: path, isByHand: place.isByHand, unseen: place.unseen.map { path + $0.dropFirst(place.path.count) }, addedBy: step)
      change { content in
        content.places.removeAll { $0.path == place.path }
        if let there = content.places.first(where: { keys.key($0.path) == keys.key(path) }) { now.addedBy = there.addedBy == step ? step : nil }
        else { content.places.append(now) }
      }
      return (place, now)
    }
  }

  /// once the photos are back. a row stays where the library has others: those
  /// that could not go back, and what was found or added there meanwhile
  func putBack(_ rows: [Followed], for back: [RelocatedPhoto]) {
    let there = rows.isEmpty ? [] : PhotoLibrary.files().map(\.path)
    for (was, now) in rows where back.contains(where: { FolderKeys.isWithin($0.from, was.path) }) {
      if let step = now.addedBy, !there.contains(where: { FolderKeys.isWithin($0, now.path) }) {
        change { content in content.places.removeAll { $0.path == now.path && $0.addedBy == step } }
      }
      putBack(was)
    }
  }

  /// `notes`: what join() took away. `others`: Step's
  func keepApart(_ back: [RelocatedPhoto], _ notes: [String: FolderNote], others: Set<Int>) {
    let letGo = back.map { LetGo($0, isOther: others.contains($0.photo)) }
    change { content in
      content.letGo.removeAll { was in letGo.contains { $0.from == was.from && $0.to == was.to } }
      content.letGo += letGo
      for one in back {
        content.apart.insert(MissingPhotos.pair(one.from, one.to))
        if content.notes[one.to] == nil { content.notes[one.to] = notes[one.to] }
      }
    }
  }
  /// the files are photos of the library. the notes there were of them
  func join(_ located: [RelocatedPhoto]) -> [String: FolderNote] {
    change { content in
      var notes: [String: FolderNote] = [:]
      for one in located {
        content.apart.remove(MissingPhotos.pair(one.from, one.to))
        content.letGo.removeAll { $0.from == one.from && $0.to == one.to }
        notes[one.to] = content.notes.removeValue(forKey: one.to)
      }
      return notes
    }
  }
}
