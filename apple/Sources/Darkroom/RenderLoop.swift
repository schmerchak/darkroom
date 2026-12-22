import DarktableKit
import Foundation

/// renders on its own thread whenever the session has changes it has not
/// rendered yet. the UI only queues values and kicks; it never waits.
/// changes render as drafts, at a fraction of the resolution, so that a
/// drag updates at display rate; once they stop for `settle`, the view
/// renders again at full resolution
final class RenderLoop: @unchecked Sendable {
  /// the draft's share of the viewport's width and height
  static let draft = 0.25
  /// how long changes must stop before the full-resolution render
  static let settle = DispatchTimeInterval.milliseconds(150)


  let session: EditSession
  private let wake = DispatchSemaphore(value: 0)
  private var rendered: UInt64 = .max
  private let stopped = ManagedAtomicFlag()
  private let holding = ManagedAtomicFlag()
  private let onFrame: @Sendable (Frame, Duration) -> Void
  private let onHistograms: @Sendable () -> Void

  /// onHistograms: the curves' histograms were collected again, after the
  /// frame onFrame was handed
  init(session: EditSession, onFrame: @escaping @Sendable (Frame, Duration) -> Void,
       onHistograms: @escaping @Sendable () -> Void = {}) {
    self.session = session
    self.onFrame = onFrame
    self.onHistograms = onHistograms
    // the thread keeps the loop alive until stop()
    let thread = Thread { [self] in run() }
    thread.name = "darktable render"
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  func kick() { wake.signal() }

  /// for test scripts: keep the last draft on the canvas, instead of
  /// rendering the view again at full resolution once changes stop, so
  /// that a draft and the frame that replaces it can be compared
  func holdDrafts(_ hold: Bool) {
    if hold { holding.set() } else { holding.clear() }
    wake.signal()
  }

  /// end the thread after the pass in progress
  func stop() {
    stopped.set()
    wake.signal()
  }

  private func run() {
    // the last frame shown is a draft
    var drafted = false
    while !stopped.isSet {
      if drafted {
        if wake.wait(timeout: .now() + Self.settle) == .timedOut {
          if holding.isSet { continue }
          session.setDraft(1)
          drafted = false
          // the curves' histograms after the sharp frame is out: never
          // before it, and not during a drag's drafts
          if pass(), session.renderHistograms() { onHistograms() }
          continue
        }
      } else {
        wake.wait()
      }
      // changes that arrive during a pass are picked up by the next one,
      // so a drag gets a frame per pass and the last value always lands
      while !stopped.isSet && session.generation != rendered {
        session.setDraft(Self.draft)
        drafted = true
        guard pass() else { break }
      }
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

final class ManagedAtomicFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false
  var isSet: Bool { lock.withLock { value } }
  func set() { lock.withLock { value = true } }
  func clear() { lock.withLock { value = false } }
}
