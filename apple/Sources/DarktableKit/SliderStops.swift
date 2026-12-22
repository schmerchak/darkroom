/// the whole numbers an integer setting's slider stops at. SwiftUI's
/// Slider draws a tick mark per step and lays them out at a cost that
/// grows faster than their number: rawprepare's crop sliders (0...65535)
/// hung the main thread. a range with more stops than can be
/// told apart gets a continuous slider, snapped to whole numbers instead
public enum SliderStops {
  /// the most stops marked on a slider: about 12 pt apart across the
  /// inspector
  public static let maxMarked = 25

  /// the step to give Slider, or nil for a continuous one
  public static func step(for range: ClosedRange<Double>) -> Double? {
    range.upperBound - range.lowerBound + 1 <= Double(maxMarked) ? 1 : nil
  }

  /// a continuous slider's value as the whole number it stands for
  public static func snap(_ value: Double, in range: ClosedRange<Double>) -> Double {
    min(max(value.rounded(), range.lowerBound), range.upperBound)
  }
}
