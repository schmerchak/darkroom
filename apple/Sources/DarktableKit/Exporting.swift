import Foundation
import Observation

/// what an export runs: ExportJob, or a test's
public protocol ExportWork: Sendable {
  var count: Int { get }
  /// images done. any thread
  var done: Int { get }
  /// the one being exported, by its place in the list. any thread
  var at: Int? { get }
  /// blocking: on a worker, once only. `each` gets an image that is done, with
  /// its place
  func run(each: (Int, ExportResult.Image) -> Void) -> ExportResult
  /// any thread
  func cancel()
}

extension ExportWork {
  public func run() -> ExportResult { run { _, _ in } }
}

extension ExportJob: ExportWork {}

/// why an export did not start
public enum ExportProblem: Error, Equatable {
  /// the engine did not take the settings, or there is no photo
  case refused
  /// what was changed last is not in the library, which an export reads
  case notSaved
  /// Photos is not to get new photos from the app
  case noPhotos
  /// photos of a folder on this Mac did not get into the library
  case notAdded

  public var title: String {
    switch self {
    case .refused: "The export could not start."
    case .notSaved, .notAdded: "Nothing was exported."
    case .noPhotos: "Darkroom isn’t allowed to add to Photos."
    }
  }
  public var message: String {
    switch self {
    case .refused: "Check the settings and try again."
    case .notAdded: "The photos could not be added to the library, which an export reads."
    case .notSaved: "The latest changes could not be saved, so the export would lack them. Make sure that the startup disk isn’t full, then try again."
    case .noPhotos: "Open System Settings > Privacy & Security > Photos, and allow Darkroom to add photos."
    }
  }
}

/// an export, from the moment it is asked for until its files are there
@MainActor @Observable
public final class Exporting {
  public enum Phase: Equatable, Sendable {
    case idle
    case running(done: Int, count: Int)
    case finished(ExportResult)
  }
  public private(set) var phase = Phase.idle { didSet { onPhase?(phase) } }
  @ObservationIgnored public var onPhase: ((Phase) -> Void)?
  public var isRunning: Bool { if case .running = phase { true } else { false } }
  /// it was asked to stop, and does so soon
  public private(set) var isStopping = false

  @ObservationIgnored private var job: (any ExportWork)?
  @ObservationIgnored private var worker: Task<Void, Never>?

  public init() {}

  /// `prepare` saves what is to be exported and makes the job. `finished` is
  /// not called for one that did not start: `failed` is
  public func start(count: Int = 1, _ prepare: @escaping @MainActor () async throws -> any ExportWork,
                    finished: @escaping @MainActor (ExportResult) -> Void, failed: @escaping @MainActor (ExportProblem) -> Void) {
    guard !isRunning else { return }
    isStopping = false
    phase = .running(done: 0, count: count)
    worker = Task {
      let result: ExportResult
      do {
        let job = try await prepare()
        // stopped while the edit was being saved: there was no job to tell
        result = isStopping ? ExportResult(canceled: true, images: []) : await run(job)
      } catch {
        guard isStopping else {
          phase = .idle
          return failed(error as? ExportProblem ?? .refused)
        }
        result = ExportResult(canceled: true, images: [])
      }
      isStopping = false
      phase = .finished(result)
      finished(result)
    }
  }

  private func run(_ job: any ExportWork) async -> ExportResult {
    self.job = job
    defer { self.job = nil }
    phase = .running(done: 0, count: job.count)
    let watch = Task {
      while !Task.isCancelled {
        let now = Phase.running(done: job.done, count: job.count)
        if phase != now { phase = now }
        try? await Task.sleep(for: .milliseconds(100))
      }
    }
    // a pipe of its own, on a worker: the window's renders go on
    let result = await Task.detached(priority: .utility) { job.run() }.value
    watch.cancel()
    return result
  }

  /// the image being exported now, by its place in the list
  public var at: Int? { job?.at }

  /// stop before the next image; the one being rendered is not kept
  public func cancel() {
    guard isRunning else { return }
    isStopping = true
    job?.cancel()
  }

  /// once nothing is being exported, and no file of it is left half written
  public func finished() async {
    while isRunning, let worker { await worker.value }
  }

}
