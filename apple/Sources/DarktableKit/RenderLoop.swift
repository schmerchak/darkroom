import Foundation
import Synchronization

/// renders on its own thread whenever the session has changes it has not
/// rendered yet. the UI only queues values and kicks; it never waits.
/// changes render as drafts, at a fraction of the resolution, so that a
/// drag updates at display rate; once they stop for `settle`, the view
/// renders again at full resolution
public final class RenderLoop: @unchecked Sendable {
  /// the draft's share of the viewport's width and height
  static let draft = 0.25
  /// how long changes must stop before the full-resolution render
  static let settle = DispatchTimeInterval.milliseconds(150)

  let session: EditSession
  private let wake = DispatchSemaphore(value: 0)
  private var rendered: UInt64 = .max
  private let stopped = ManagedAtomicFlag()
  private let holding = ManagedAtomicFlag()
  private let paused = ManagedAtomicFlag()
  /// the generation that was to be rendered sharp
  private let sharp = Mutex<UInt64?>(nil)
  private let onFrame: @Sendable (Frame, Duration) -> Void
  private let collect: @Sendable () -> Void

  /// onHistograms: the curves' histograms were collected again, after the
  /// frame onFrame was handed
  public convenience init(session: EditSession, onFrame: @escaping @Sendable (Frame, Duration) -> Void,
                          onHistograms: @escaping @Sendable () -> Void = {}) {
    self.init(session: session, onFrame: onFrame, collect: { HistogramWorker.shared.kick(session, done: onHistograms) })
  }

  /// `collect`: have the curves' histograms collected
  init(session: EditSession, onFrame: @escaping @Sendable (Frame, Duration) -> Void, collect: @escaping @Sendable () -> Void) {
    self.session = session
    self.onFrame = onFrame
    self.collect = collect
    // the thread keeps the loop alive until stop()
    let thread = Thread { [self] in run() }
    thread.name = "darktable render"
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  public func kick() { wake.signal() }

  /// for test scripts: keep the last draft on the canvas, instead of
  /// rendering the view again at full resolution once changes stop, so
  /// that a draft and the frame that replaces it can be compared
  public func holdDrafts(_ hold: Bool) {
    if hold { holding.set() } else { holding.clear() }
    wake.signal()
  }

  /// the canvas is out of sight: changes wait until resume(), which renders
  /// them at full resolution
  public func pause() { paused.set() }
  public func resume() {
    guard paused.isSet else { return }
    // first: the thread may be awake for a change made meanwhile
    renderSharpNext()
    paused.clear()
    wake.signal()
  }

  /// render the change just made at full resolution, with no draft first: one
  /// of what the canvas shows (crop mode) rather than a drag. if there was
  /// none, the next is a draft as ever. the
  /// frame on screen stays until the sharp one replaces it, where a draft
  /// would blur it for a pass. on the ARW at fit the first entry into crop
  /// mode costs a draft pass about as long as the full one (every cache
  /// line misses either way), so the draft gains nothing there either
  public func renderSharpNext() {
    let generation = session.generation
    sharp.withLock { $0 = generation }
    wake.signal()
  }

  private func takeSharp() -> Bool {
    sharp.withLock {
      defer { $0 = nil }
      return $0 != nil && $0 != rendered
    }
  }

  /// end the thread after the pass in progress
  public func stop() {
    stopped.set()
    wake.signal()
    HistogramWorker.shared.cancel(session)
  }

  private func run() {
    // the last frame shown is a draft
    var drafted = false
    while !stopped.isSet {
      if drafted, !paused.isSet {
        if wake.wait(timeout: .now() + Self.settle) == .timedOut {
          if holding.isSet || paused.isSet { continue }
          session.setDraft(1)
          drafted = false
          // the curves' histograms after the sharp frame is out: never
          // before it, and not during a drag's drafts. on a thread of
          // their own, so that an edit arriving meanwhile is not held up
          if pass() { collect() }
          continue
        }
      } else {
        wake.wait()
      }
      // changes that arrive during a pass are picked up by the next one,
      // so a drag gets a frame per pass and the last value always lands
      var sharpened = false
      while !stopped.isSet && !paused.isSet && session.generation != rendered {
        let full = takeSharp()
        session.setDraft(full ? 1 : Self.draft)
        drafted = !full
        sharpened = false
        guard pass() else { break }
        sharpened = full
      }
      // no settling follows a sharp frame
      if sharpened, !stopped.isSet { collect() }
    }
  }

  @discardableResult
  private func pass() -> Bool {
    let clock = ContinuousClock()
    let start = clock.now
    guard let frame = session.render() else { return false }
    rendered = frame.generation
    onFrame(frame, clock.now - start)
    return true
  }
}

/// runs the curves' histogram pass beside the render thread, as darktable
/// runs its preview pipe on a worker of its own. one thread for the app,
/// for whichever session asks last: the pass's OpenMP regions start worker
/// threads that take this thread's low QoS, and libomp may hand a thread's
/// workers on to another once it ends, such as the next image's render
/// thread. a kick that arrives during a pass runs one more after it
public final class HistogramWorker: @unchecked Sendable {
  public static let shared = HistogramWorker()

  private let lock = NSLock()
  private struct Job {
    let session: EditSession
    /// Adjust's, while it wants a render of the whole image
    var overview: LiveHistogram?
    let done: @Sendable () -> Void
  }
  private var job: Job?
  /// overviews start no closer together than this: a drag zoomed in asks
  /// for one with each draft, and its drafts share the GPU with them
  private static let overviewInterval = 0.1
  private let wake = DispatchSemaphore(value: 0)

  private init() {
    let thread = Thread { [self] in run() }
    thread.name = "darktable histograms"
    // below the render thread: the pass's work then gives way to a draft's.
    // measured with CurveHistogramLatencyTests, a draft made during the pass
    // took 9-16 ms at .background against 14-28 ms at .userInitiated (10-11
    // ms with no pass beside it)
    thread.qualityOfService = .background
    thread.start()
  }

  /// bring the session's histograms up to date, then call done if they
  /// were collected again
  /// `overview`: also hand it the whole image as edited
  public func kick(_ session: EditSession, overview: LiveHistogram? = nil, done: @escaping @Sendable () -> Void) {
    lock.withLock {
      let asked = job?.session === session ? job?.overview : nil
      job = Job(session: session, overview: overview ?? asked, done: done)
    }
    wake.signal()
  }

  /// forget a pass the session asked for and that has not started
  func cancel(_ session: EditSession) {
    lock.withLock { if job?.session === session { job = nil } }
  }

  private func run() {
    var lastOverview = Date.distantPast
    while true {
      wake.wait()
      if lock.withLock({ job?.overview != nil }) {
        Thread.sleep(forTimeInterval: max(0, Self.overviewInterval + lastOverview.timeIntervalSinceNow))
        lastOverview = Date()
      }
      // the pass brings the edit as it stands: earlier kicks need no pass
      // of their own
      guard let next = lock.withLock({ () -> Job? in
        defer { job = nil }
        return job
      }) else { continue }
      if let overview = next.overview, overview.wantsOverview {
        overview.overview(next.session.renderOverview())
        next.done()
      } else if next.session.renderHistograms() {
        next.done()
      }
    }
  }
}

public final class ManagedAtomicFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false
  public init() {}
  public var isSet: Bool { lock.withLock { value } }
  public func set() { lock.withLock { value = true } }
  func clear() { lock.withLock { value = false } }
  /// whether it was set, clearing it
  func take() -> Bool {
    lock.withLock {
      defer { value = false }
      return value
    }
  }
}
