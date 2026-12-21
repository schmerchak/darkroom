import DarktableKit
import Foundation

/// renders on its own thread whenever the session has changes it has not
/// rendered yet. the UI only queues values and kicks; it never waits
final class RenderLoop: @unchecked Sendable {
  let session: EditSession
  private let wake = DispatchSemaphore(value: 0)
  private var rendered: UInt64 = .max
  private let stopped = ManagedAtomicFlag()
  private let onFrame: @Sendable (Frame, Duration) -> Void

  init(session: EditSession, onFrame: @escaping @Sendable (Frame, Duration) -> Void) {
    self.session = session
    self.onFrame = onFrame
    // the thread keeps the loop alive until stop()
    let thread = Thread { [self] in run() }
    thread.name = "darktable render"
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  func kick() { wake.signal() }

  /// end the thread after the pass in progress
  func stop() {
    stopped.set()
    wake.signal()
  }

  private func run() {
    let clock = ContinuousClock()
    while !stopped.isSet {
      wake.wait()
      // changes that arrive during a pass are picked up by the next one,
      // so a drag gets a frame per pass and the last value always lands
      while !stopped.isSet && session.generation != rendered {
        let start = clock.now
        guard let frame = session.render() else { break }
        rendered = frame.generation
        onFrame(frame, clock.now - start)
      }
    }
  }
}

final class ManagedAtomicFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false
  var isSet: Bool { lock.withLock { value } }
  func set() { lock.withLock { value = true } }
}
