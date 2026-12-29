import Foundation
import ImageIO
import Observation
import Synchronization

/// what came of an import from Photos
public struct PhotosReport: Equatable, Sendable {
  public internal(set) var copied = 0
  /// the same file was there
  public internal(set) var skipped = 0
  public internal(set) var failures: [FileFailure] = []
  /// photos it did not get to
  public internal(set) var left = 0
  public internal(set) var isStopped = false
  public internal(set) var library = AddReport()

  /// all that did not go as asked
  public var problems: [FileFailure] {
    failures + library.failures.map { FileFailure(path: $0.path, reason: "Not in the library. \($0.reason)") }
  }

  public var summary: String {
    var parts = isStopped ? ["Import stopped."] : []
    if copied > 0 || (skipped == 0 && problems.isEmpty && !isStopped) { parts.append("\(copied.photos) imported from Photos.") }
    if skipped > 0 { parts.append(skipped == 1 ? "1 was already there." : "\(skipped.formatted()) were already there.") }
    if !problems.isEmpty { parts.append("\(problems.count.formatted()) couldn’t be imported.") }
    return parts.joined(separator: " ")
  }
}

/// photos of the Photos app that are to be imported: what the sheet asks. the
/// folder is the one cards are copied to
@MainActor @Observable
public final class PhotosOffer: Identifiable {
  /// nil until they are chosen
  public private(set) var ids: [String]?
  public let to: CardOffer

  public init(settingsIn directory: URL) { to = CardOffer([], on: [], settingsIn: directory) }
  public func choose(_ ids: [String]) { self.ids = ids }
  public var canImport: Bool { ids?.isEmpty == false && to.trouble == nil && !to.isChecking }
}

/// copies originals out of Photos, one after the other, the way a card's are
/// copied, and adds them to the library as they come
@MainActor @Observable
public final class PhotosImporting {
  public enum Phase: Equatable, Sendable {
    case idle
    case running(done: Int, count: Int, fraction: Double)
    case finished(PhotosReport)
  }
  public private(set) var phase = Phase.idle { didSet { onPhase?(phase) } }
  @ObservationIgnored public var onPhase: ((Phase) -> Void)?
  public var isRunning: Bool { if case .running = phase { true } else { false } }
  public private(set) var isStopping = false

  @ObservationIgnored public var onAdded: (() -> Void)?
  @ObservationIgnored public var onFinished: ((PhotosReport) -> Void)?
  @ObservationIgnored private var worker: Task<Void, Never>?
  @ObservationIgnored private var run = 0
  @ObservationIgnored private let gate: any PhotosGate
  @ObservationIgnored private let staging: URL
  @ObservationIgnored private let add: @Sendable (String) -> AddOutcome
  @ObservationIgnored private let time: @Sendable (String) -> String?
  private nonisolated static let queue = DispatchQueue(label: "photos-importing", qos: .utility)

  /// - directory: where a photo waits until it is copied
  public convenience init(from gate: any PhotosGate, in directory: URL) {
    self.init(from: gate, in: directory, add: PhotoLibrary.add, time: PhotoLibrary.captureTime)
  }
  init(from gate: any PhotosGate, in directory: URL, add: @escaping @Sendable (String) -> AddOutcome,
       time: @escaping @Sendable (String) -> String?) {
    (self.gate, self.add, self.time) = (gate, add, time)
    staging = directory.appending(path: "photos-import")
  }

  /// one at a time: false while another runs
  @discardableResult public func start(_ ids: [String], by settings: CardSettings) -> Bool {
    guard !isRunning, !ids.isEmpty else { return false }
    isStopping = false
    run += 1
    phase = .running(done: 0, count: ids.count, fraction: 0)
    let (run, count) = (run, ids.count), pace = Mutex(Pace())
    let tell: @Sendable (Int, Double, Bool) -> Void = { done, part, hasAdded in
      guard hasAdded || pace.withLock({ $0.isTime() }) else { return }
      DispatchQueue.main.async {
        MainActor.assumeIsolated { [weak self] in
          guard let self, run == self.run, isRunning else { return }
          phase = .running(done: done, count: count, fraction: (Double(done) + part) / Double(count))
          if hasAdded { onAdded?() }
        }
      }
    }
    let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Importing photos")
    let work = Task.detached(priority: .utility) { [gate, staging, add, time] in
      await Self.work(ids, gate, staging, settings, add, time, tell)
    }
    worker = Task {
      let report = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
      ProcessInfo.processInfo.endActivity(activity)
      isStopping = false
      phase = .finished(report)
      onFinished?(report)
    }
    return true
  }

  /// what was imported stays
  public func cancel() {
    guard isRunning else { return }
    isStopping = true
    onPhase?(phase)
    worker?.cancel()
  }
  public func finished() async { await worker?.value }

  private nonisolated static func work(_ ids: [String], _ gate: any PhotosGate, _ staging: URL, _ settings: CardSettings,
                                       _ add: @escaping @Sendable (String) -> AddOutcome, _ time: @escaping @Sendable (String) -> String?,
                                       _ tell: @escaping @Sendable (Int, Double, Bool) -> Void) async -> PhotosReport {
    var report = PhotosReport()
    let files = FileManager.default, began = Date.now
    // a crash may have left some
    try? files.removeItem(at: staging)
    defer { try? files.removeItem(at: staging) }
    var stop: CardReport.Stop?
    for (i, id) in ids.enumerated() {
      if Task.isCancelled { stop = .canceled }
      guard stop == nil else {
        report.left = ids.count - i
        break
      }
      // one of its own, as two photos can have one name
      let folder = staging.appending(path: "\(i)")
      defer { try? files.removeItem(at: folder) }
      var name = "Photo \(i + 1)"
      do {
        guard let item = await queue.run({ gate.item(id) }) else { throw PhotosProblem(reason: "Photos doesn’t have it, or doesn’t show it to this app.") }
        guard let original = item.original else { throw PhotosProblem(reason: "It has no picture.") }
        name = original.name
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        try await gate.write(original, of: item, to: file) { tell(i, $0, false) }
        try Task.checkCancellation()
        try fill(file, from: item)
        let part = await copy(folder, settings, add, time)
        report.library.merge(part.library)
        // the .xmp is ours: a photo that is there keeps the one it has
        let wrong = part.failures.filter { !$0.path.hasSuffix(".xmp") }
        report.failures += wrong
        stop = part.stop
        if part.files == 0 { throw PhotosProblem(reason: "This kind of file can’t be opened.") }
        if stop != nil, part.library.added.isEmpty, part.library.known.isEmpty {
          report.left = ids.count - i
          break
        }
        if !part.library.added.isEmpty { report.copied += 1 } else if !part.library.known.isEmpty { report.skipped += 1 }
      } catch {
        if error is CancellationError || Task.isCancelled {
          stop = .canceled
          report.left = ids.count - i
          break
        }
        report.failures.append(FileFailure(path: name, reason: (error as? PhotosProblem)?.reason ?? error.localizedDescription))
      }
      tell(i + 1, 0, true)
    }
    switch stop {
    case .diskFull: report.failures.append(FileFailure(path: settings.folder, reason: "The disk is full."))
    case .diskGone, .cardGone: report.failures.append(FileFailure(path: settings.folder, reason: "It is no longer there."))
    case .canceled, nil: break
    }
    report.isStopped = stop != nil
    (report.library.began, report.library.ended) = (began, .now)
    return report
  }

  private nonisolated static func copy(_ folder: URL, _ settings: CardSettings, _ add: @escaping @Sendable (String) -> AddOutcome,
                                       _ time: @escaping @Sendable (String) -> String?) async -> CardReport {
    let isCanceled = Mutex(false)
    return await withTaskCancellationHandler {
      await queue.run {
        var copy = CardCopy()
        copy.isCanceled = { isCanceled.withLock { $0 } }
        copy.arrived = { paths in
          var report = AddReport()
          for path in paths { report.note(autoreleasepool { add(path) }, of: path) }
          return report
        }
        return copy.run(CardFiles(in: [folder], time: time).groups, by: settings.organize, to: settings.folder)
      }
    } onCancel: { isCanceled.withLock { $0 = true } }
  }

  /// what Photos knows and the file does not, the place and the time, goes
  /// into an .xmp beside it, which the library reads as it adds the photo. the
  /// file stays as it was shot
  private nonisolated static func fill(_ file: URL, from item: PhotosItem) throws {
    if let date = item.date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path) }
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
          let has = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return }
    let exif = has[kCGImagePropertyExifDictionary] as? [CFString: Any], gps = has[kCGImagePropertyGPSDictionary] as? [CFString: Any]
    let isDated = exif?[kCGImagePropertyExifDateTimeOriginal] != nil, isPlaced = gps?[kCGImagePropertyGPSLatitude] != nil
    guard let xmp = sidecar(place: isPlaced ? nil : item.place, date: isDated ? nil : item.date) else { return }
    try Data(xmp.utf8).write(to: file.appendingPathExtension("xmp"))
  }

  static nonisolated func sidecar(place: PhotosItem.Place?, date: Date?, in zone: TimeZone = .current) -> String? {
    var facts: [String] = []
    if let place {
      func text(_ degrees: Double, _ plus: String, _ minus: String) -> String {
        let size = abs(degrees), whole = size.rounded(.down)
        return String(format: "%d,%.6f", locale: Locale(identifier: "en_US_POSIX"), Int(whole), (size - whole) * 60) + (degrees < 0 ? minus : plus)
      }
      facts.append("exif:GPSLatitude=\"\(text(place.latitude, "N", "S"))\" exif:GPSLongitude=\"\(text(place.longitude, "E", "W"))\"")
    }
    if let date {
      let format = DateFormatter()
      (format.locale, format.timeZone, format.dateFormat) = (Locale(identifier: "en_US_POSIX"), zone, "yyyy:MM:dd HH:mm:ss")
      facts.append("exif:DateTimeOriginal=\"\(format.string(from: date))\"")
    }
    guard !facts.isEmpty else { return nil }
    return """
      <?xml version="1.0" encoding="UTF-8"?>
      <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="" xmlns:exif="http://ns.adobe.com/exif/1.0/" \(facts.joined(separator: " "))/>
      </rdf:RDF></x:xmpmeta>
      """
  }
}

/// an export whose files go to Photos: made in a folder that is gone after,
/// and each added as a new photo
public final class PhotosExport: ExportWork {
  private let job: any ExportWork
  private let gate: any PhotosGate
  private let folder: URL
  private let isCanceled = Mutex(false)

  public init(_ job: any ExportWork, to gate: any PhotosGate, by folder: URL) { (self.job, self.gate, self.folder) = (job, gate, folder) }
  deinit { try? FileManager.default.removeItem(at: folder) }

  public static func newFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "photos-export-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  public var count: Int { job.count }
  public var done: Int { job.done }
  public var at: Int? { job.at }
  public func cancel() {
    isCanceled.withLock { $0 = true }
    job.cancel()
  }

  /// each is added as it is made: what is done when it is stopped is there,
  /// and the disk needs no room for all of them
  public func run(each: (Int, ExportResult.Image) -> Void) -> ExportResult {
    var images: [Int: ExportResult.Image] = [:]
    let made = job.run { i, image in
      let image = add(image)
      images[i] = image
      each(i, image)
    }
    return ExportResult(canceled: made.canceled || isCanceled.withLock { $0 },
                        images: made.images.enumerated().map { images[$0] ?? $1 })
  }

  private func add(_ image: ExportResult.Image) -> ExportResult.Image {
    guard image.status == .exported else { return image }
    let files = image.files.map { URL(filePath: $0) }
    defer { for file in files { try? FileManager.default.removeItem(at: file) } }
    if isCanceled.withLock({ $0 }) { return .init(source: image.source, status: .canceled, files: [], error: nil) }
    do {
      for file in files { try gate.add(file) }
      // where they were is no place to show
      return .init(source: image.source, status: .exported, files: [], error: nil, changed: image.changed)
    } catch {
      let reason = (error as? PhotosProblem)?.reason ?? error.localizedDescription
      return .init(source: image.source, status: .failed, files: [], error: reason)
    }
  }
}
