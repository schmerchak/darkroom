import Observation

/// a value computed from observable state, for views to read in its place.
/// it is recomputed after any state it read changes, and set only when the
/// outcome differs: a view reading it is redrawn when the outcome changes,
/// not on every edit to what went into it. the Adjust panel's layout reads
/// every setting of exposure, among others, and redrew the panel on each
/// tick of an exposure drag while it read them itself (F73)
@MainActor @Observable
public final class Derived<Value: Equatable> {
  public private(set) var value: Value
  @ObservationIgnored private let compute: @MainActor () -> Value
  @ObservationIgnored private let active: @MainActor () -> Bool
  @ObservationIgnored private let every: Duration
  @ObservationIgnored private var computedAt: ContinuousClock.Instant?

  /// `while`: whether anyone needs the value now. while not, it keeps the
  /// last one and watches only this, so that edits cost nothing; it
  /// catches up when it is needed again.
  /// `every`: a change sooner than this after the last computation waits
  /// for it to pass, together with those that follow
  public init(while active: @escaping @MainActor () -> Bool = { true }, every: Duration = .zero,
              _ compute: @escaping @MainActor () -> Value) {
    self.compute = compute
    self.active = active
    self.every = every
    value = compute()
    watch()
  }

  /// computes the value, and computes it again the next time the main
  /// actor runs after something it read changes. not at once: the change
  /// is announced before it is made
  private func watch() {
    let new = withObservationTracking { active() ? compute() : nil } onChange: { [weak self] in
      Task { @MainActor in
        if let self, let last = self.computedAt, last.duration(to: .now) < self.every {
          try? await Task.sleep(until: last + self.every)
        }
        self?.watch()
      }
    }
    computedAt = .now
    if let new, new != value { value = new }
  }
}
