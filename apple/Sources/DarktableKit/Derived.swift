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

  public init(_ compute: @escaping @MainActor () -> Value) {
    self.compute = compute
    value = compute()
    watch()
  }

  /// computes the value, and computes it again the next time the main
  /// actor runs after something it read changes. not at once: the change
  /// is announced before it is made
  private func watch() {
    let new = withObservationTracking(compute) { [weak self] in
      Task { @MainActor in self?.watch() }
    }
    if new != value { value = new }
  }
}
