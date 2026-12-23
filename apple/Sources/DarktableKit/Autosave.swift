import Foundation

/// when an edit is saved without being asked: once it has rested for
/// `quiet`, and in continuous editing every `longest`, between two drags.
/// so a crash loses about the last second. darktable saves at the first
/// change after 10 s (develop.c, _dev_auto_save()), which leaves the last
/// ones until the image is closed
@MainActor
public final class Autosave {
  private let quiet: Duration
  private let longest: Duration
  private let save: () async -> Void
  private let time: Time

  /// the first and the last change not saved yet
  private var unsaved: (first: Duration, last: Duration)?
  private var dragging = false
  private var urgent = false
  private var stopped = false
  private var running: Task<Void, Never>?
  private var sleep: Task<Void, Never>?

  /// the time since some start, and a sleep until a time that ends early
  /// when its task is cancelled: tests bring their own
  struct Time {
    var now: () -> Duration
    var sleep: @MainActor (Duration) async -> Void

    static var system: Time {
      let clock = ContinuousClock(), start = clock.now
      return Time(now: { clock.now - start }, sleep: { try? await clock.sleep(until: start + $0) })
    }
  }

  /// `save` writes the edit as it stands when called, off the main actor
  public convenience init(save: @escaping () async -> Void) {
    self.init(quiet: .seconds(1), longest: .seconds(10), time: .system, save: save)
  }

  init(quiet: Duration, longest: Duration, time: Time, save: @escaping () async -> Void) {
    self.quiet = quiet
    self.longest = longest
    self.time = time
    self.save = save
  }

  /// the edit changed. cheap: a drag calls it at 120 Hz
  public func changed() {
    guard !stopped else { return }
    let now = time.now()
    unsaved = (unsaved?.first ?? now, now)
    if running == nil { running = Task { await run() } }
  }

  /// a control is held: only a pause in the drag saves, until it ends
  public func dragging(_ active: Bool) {
    dragging = active
    // a save that has come due waits no longer
    if !active { sleep?.cancel() }
  }

  /// save what is not saved yet at once, as when the app is left
  public func now() {
    guard unsaved != nil else { return }
    urgent = true
    sleep?.cancel()
  }

  /// no more saves: the session closes, which saves the rest. returns once
  /// one in progress has ended
  public func stop() async {
    stopped = true
    unsaved = nil
    sleep?.cancel()
    await running?.value
  }

  private func run() async {
    while let (first, last) = unsaved {
      let due = dragging ? last + quiet : min(last + quiet, first + longest)
      if !urgent, time.now() < due {
        let sleep = Task { await time.sleep(due) }
        self.sleep = sleep
        await sleep.value
        self.sleep = nil
        continue
      }
      unsaved = nil
      urgent = false
      await save()
    }
    running = nil
  }
}
