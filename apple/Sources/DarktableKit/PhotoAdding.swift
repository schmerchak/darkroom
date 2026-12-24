import Foundation
import Observation
import Synchronization

/// what became of one file
public enum AddOutcome: Equatable, Sendable {
  case added(photo: Int, folder: Int)
  /// it stays as it is, with its edits and marks
  case known(photo: Int, folder: Int)
  /// why, as a sentence
  case failed(String)
}

public struct FileFailure: Equatable, Sendable, Identifiable {
  public let path: String
  public let reason: String
  public var id: String { path }
  public var name: String { (path as NSString).lastPathComponent }

  public init(path: String, reason: String) { (self.path, self.reason) = (path, reason) }
}

public struct AddReport: Equatable, Sendable {
  /// the photos' ids, in the order they came
  public internal(set) var added: [Int] = []
  public internal(set) var known: [Int] = []
  public internal(set) var failures: [FileFailure] = []
  public internal(set) var isCanceled = false
  /// the library's folders the photos are in, those known too
  public internal(set) var folders: Set<Int> = []
  /// what was asked for is one folder
  public internal(set) var isOneFolder = false
  public internal(set) var began = Date.distantFuture
  public internal(set) var ended = Date.distantPast

  public init() {}

  mutating func note(_ outcome: AddOutcome, of path: String) {
    switch outcome {
    case .added(let photo, let folder):
      added.append(photo)
      folders.insert(folder)
    case .known(let photo, let folder):
      known.append(photo)
      folders.insert(folder)
    case .failed(let reason): failures.append(FileFailure(path: path, reason: reason))
    }
  }

  mutating func merge(_ other: AddReport) {
    added += other.added
    known += other.known
    failures += other.failures
    folders.formUnion(other.folders)
  }

  /// the photos added, as a source
  public var lastImport: PhotoSource? { last?.source }

  /// another import may run at the same time: theirs are told apart by id
  public var last: LastImport? {
    added.isEmpty ? nil : LastImport(began: began, ended: ended, photos: added.sorted().reduce(into: []) { runs, photo in
      if let run = runs.last, run.upperBound + 1 == photo { runs[runs.count - 1] = run.lowerBound...photo } else { runs.append(photo...photo) }
    })
  }

  /// what to show of it: the folder that was asked for, or else what was
  /// added. with nothing new, the folder that has what is there
  public var source: PhotoSource? {
    if isOneFolder || added.isEmpty, folders.count == 1 { return .folder(folders.first!) }
    return lastImport
  }
}

/// adds files and folders to the library where they are, on a worker, one
/// photo after another. more can be asked for on the way
@MainActor @Observable
public final class PhotoAdding {
  public enum Phase: Equatable, Sendable {
    case idle
    /// `found` grows while the folders are looked through
    case running(done: Int, found: Int, isLooking: Bool)
    case finished(AddReport)
  }

  public private(set) var phase = Phase.idle
  public var isRunning: Bool { if case .running = phase { true } else { false } }

  /// photos are in the library, some at a time
  @ObservationIgnored public var onAdded: (([Int]) -> Void)?
  @ObservationIgnored public var onFinished: ((AddReport) -> Void)?

  private struct State {
    var waiting: [[URL]] = []
    var isCanceled = false
    var done = 0, found = 0, isLooking = true
    var report = AddReport()
    /// how many of the added were told of
    var told = 0
  }
  private final class Run: Sendable { let state = Mutex(State()) }
  @ObservationIgnored private var run: Run?
  @ObservationIgnored private var worker: Task<Void, Never>?
  @ObservationIgnored private var dismissing: Task<Void, Never>?
  @ObservationIgnored private let add: @Sendable (String) -> AddOutcome
  @ObservationIgnored private let look: @Sendable ([URL], () -> Bool) -> PhotoFiles
  @ObservationIgnored private let noteStays: Duration
  /// the canvas's work goes first
  private static let queue = DispatchQueue(label: "photo-adding", qos: .utility)

  public convenience init() { self.init(add: PhotoLibrary.add) }

  init(noteStays: Duration = .seconds(8), look: @escaping @Sendable ([URL], () -> Bool) -> PhotoFiles = { PhotoFiles(in: $0, isCanceled: $1) },
       add: @escaping @Sendable (String) -> AddOutcome) {
    (self.noteStays, self.look, self.add) = (noteStays, look, add)
  }

  public func add(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    if let run, !run.state.withLock({ $0.isCanceled }) {
      run.state.withLock { $0.waiting.append(urls) }
      return
    }
    dismissing?.cancel()
    let last = worker, run = Run()
    run.state.withLock {
      $0.waiting = [urls]
      $0.report.began = .now
    }
    self.run = run
    phase = .running(done: 0, found: 0, isLooking: true)
    worker = Task {
      await last?.value
      // it takes what is asked for until here, on the main thread
      repeat {
        await withCheckedContinuation { done in
          Self.queue.async { [look, add] in
            Self.work(run, look, add) { [weak self] in self?.tell(run) }
            done.resume()
          }
        }
      } while run.state.withLock { !$0.waiting.isEmpty && !$0.isCanceled }
      finish(run)
    }
  }

  /// what was added stays
  public func cancel() { run?.state.withLock { $0.isCanceled = true } }

  /// once nothing is being added
  public func finished() async {
    while isRunning, let worker { await worker.value }
  }

  public func dismissNote() {
    dismissing?.cancel()
    if !isRunning { phase = .idle }
  }

  private nonisolated static func work(_ run: Run, _ look: ([URL], () -> Bool) -> PhotoFiles, _ add: (String) -> AddOutcome,
                                      tell: @escaping @MainActor @Sendable () -> Void) {
    var last = ContinuousClock.now
    func isCanceled() -> Bool { run.state.withLock { $0.isCanceled } }
    while let urls = run.state.withLock({ $0.isCanceled || $0.waiting.isEmpty ? nil : $0.waiting.removeFirst() }) {
      run.state.withLock { $0.isLooking = true }
      let files = look(urls, isCanceled)
      let isOneFolder = urls.count == 1 && (try? urls[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
      run.state.withLock {
        // the first that is asked for, and nothing more
        $0.report.isOneFolder = isOneFolder && $0.found == 0 && $0.waiting.isEmpty
        // cut short, it has not looked at everything
        $0.isLooking = $0.isCanceled
        $0.found += files.paths.count
        $0.report.failures += files.closed.map { FileFailure(path: $0, reason: "It can’t be opened.") }
      }
      for path in files.paths {
        guard !isCanceled() else { break }
        let outcome = autoreleasepool { add(path) }
        run.state.withLock {
          $0.report.note(outcome, of: path)
          $0.done += 1
        }
        // a count no one could read would only keep the main thread busy
        if .now - last > .milliseconds(100) {
          last = .now
          DispatchQueue.main.async { MainActor.assumeIsolated(tell) }
        }
      }
    }
  }

  private func tell(_ run: Run) {
    guard run === self.run else { return }
    let (now, added) = run.state.withLock { s in
      defer { s.told = s.report.added.count }
      return (Phase.running(done: s.done, found: s.found, isLooking: s.isLooking), Array(s.report.added[s.told...]))
    }
    if phase != now { phase = now }
    if !added.isEmpty { onAdded?(added) }
  }

  private func finish(_ run: Run) {
    tell(run)
    let report = run.state.withLock { s in
      s.report.ended = .now
      // pressed as the last was added, it changed nothing
      s.report.isCanceled = s.isCanceled && (s.isLooking || s.done < s.found || !s.waiting.isEmpty)
      return s.report
    }
    // another began after a cancel
    if run === self.run {
      self.run = nil
      phase = .finished(report)
      // what went wrong stays to be read
      if report.failures.isEmpty {
        dismissing = Task {
          try? await Task.sleep(for: noteStays)
          if !Task.isCancelled { dismissNote() }
        }
      }
    }
    onFinished?(report)
  }
}

/// when the last import began and ended, and what it added, kept beside the
/// library it is of
public struct LastImport: Codable, Equatable, Sendable {
  public let began, ended: Date
  /// runs of ids. nil in a file of an earlier version: all of that time
  public let photos: [ClosedRange<Int>]?
  public var source: PhotoSource { .added(from: began, to: ended, photos: photos) }

  public init(began: Date, ended: Date, photos: [ClosedRange<Int>]? = nil) {
    (self.began, self.ended, self.photos) = (began, ended, photos)
  }

  private static func file(_ directory: URL) -> URL { directory.appending(path: "last-import.json") }

  public init?(in directory: URL) {
    guard let data = try? Data(contentsOf: Self.file(directory)),
          let last = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
    self = last
  }

  public func save(in directory: URL) {
    try? JSONEncoder().encode(self).write(to: Self.file(directory), options: .atomic)
  }
}
