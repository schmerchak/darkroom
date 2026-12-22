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

  /// `while`: whether anyone needs the value now. while not, it keeps the
  /// last one and watches only this, so that edits cost nothing; it
  /// catches up when it is needed again
  public init(while active: @escaping @MainActor () -> Bool = { true },
              _ compute: @escaping @MainActor () -> Value) {
    self.compute = compute
    self.active = active
    value = compute()
    watch()
  }

  /// computes the value, and computes it again the next time the main
  /// actor runs after something it read changes. not at once: the change
  /// is announced before it is made
  private func watch() {
    let new = withObservationTracking { active() ? compute() : nil } onChange: { [weak self] in
      Task { @MainActor in self?.watch() }
    }
    if let new, new != value { value = new }
  }
}
