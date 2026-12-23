/// the inspector's slides, one at a time. SwiftUI drops a change made
/// during a slide, and at the end of each sets the binding to where that
/// one went: a show 0.1 s after a hide was lost
public struct InspectorSlide: Sendable {
  private var began: ContinuousClock.Instant?

  /// a slide that has not told of its end by then is taken not to
  static let limit: Duration = .seconds(1)

  public init() {}

  /// a slide starts, unless one is underway: false, to be asked again at
  /// its end
  public mutating func start(at now: ContinuousClock.Instant = .now) -> Bool {
    if let began, now - began < Self.limit { return false }
    began = now
    return true
  }

  /// the binding was set: true when that is the end of the slide `going`
  /// there, false when the inspector was moved by its own means
  public mutating func ended(shown: Bool, going: Bool) -> Bool {
    guard began != nil, shown == going else { return false }
    began = nil
    return true
  }
}
