import Foundation

/// whether a list is being scrolled, for the work its rows put off until it
/// rests: a row coming into view must cost less than a display frame. each
/// row asks once; a rest starting or ending tells no row, as that would
/// redraw every one on screen
@MainActor
public final class ScrollPause {
  /// the list rests once it has not moved for this long
  private let rest: Duration
  /// between two rows' work: one a display frame at 120 Hz
  private let apart: Duration
  private let time: Autosave.Time
  private var movedAt: Duration?
  /// when the next row may do its work
  private var next: Duration = .zero

  public convenience init() { self.init(rest: .milliseconds(120), apart: .milliseconds(8), time: .system) }

  init(rest: Duration, apart: Duration, time: Autosave.Time) {
    self.rest = rest
    self.apart = apart
    self.time = time
  }

  /// the list moved
  public func moved() { movedAt = time.now() }

  public var moving: Bool { movedAt.map { time.now() < $0 + rest } ?? false }

  /// returns true once the list rests and it is the caller's turn, false
  /// when its task has ended: the row went out of view
  public func rested() async -> Bool {
    while !Task.isCancelled {
      let now = time.now()
      if let movedAt, now < movedAt + rest {
        await time.sleep(movedAt + rest)
        continue
      }
      let turn = max(now, next)
      if turn <= now {
        next = now + apart
        return true
      }
      await time.sleep(turn)
    }
    return false
  }
}
