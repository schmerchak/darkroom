import Foundation

/// a setting's value with a fixed number of decimal places. a value that
/// rounds to zero shows as "0.00", not "-0.00": exposure's black level
/// defaults to -0.000244 on raws
public struct ValueFormat: ParseableFormatStyle {
  public let fractionLength: Int
  public let locale: Locale

  public init(fractionLength: Int, locale: Locale = .autoupdatingCurrent) {
    self.fractionLength = fractionLength
    self.locale = locale
  }

  private var base: FloatingPointFormatStyle<Double> {
    FloatingPointFormatStyle<Double>(locale: locale).precision(.fractionLength(fractionLength))
  }

  public func format(_ value: Double) -> String {
    let scale = pow(10, Double(fractionLength))
    let rounded = (value * scale).rounded() / scale
    // -0 == 0: a value rounded to -0 is shown as 0
    return base.format(rounded == 0 ? 0 : rounded)
  }

  public var parseStrategy: FloatingPointParseStrategy<FloatingPointFormatStyle<Double>> {
    FloatingPointFormatStyle<Double>(locale: locale).parseStrategy
  }

  /// the value typed into a field that showed `value`, or nil when the
  /// text is what the field showed, or not a number. the field shows the
  /// value rounded, and committing that unedited would round the setting
  public func edited(_ text: String, from value: Double) -> Double? {
    guard text != format(value) else { return nil }
    return try? parseStrategy.parse(text)
  }
}
