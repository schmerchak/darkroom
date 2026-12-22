import Foundation

/// a setting's value with a fixed number of decimal places. a value that
/// rounds to zero shows as "0.00", not "-0.00": exposure's black level
/// defaults to -0.000244 on raws
public struct ValueFormat: ParseableFormatStyle {
  public let fractionLength: Int
  /// the unit shown beside the field, which may be typed after the number
  public let unit: String
  public let locale: Locale
  /// "+" before a positive value, for a scale signed about a neutral 0
  public let plusSign: Bool

  public init(fractionLength: Int, unit: String = "", plusSign: Bool = false,
              locale: Locale = .autoupdatingCurrent) {
    self.fractionLength = fractionLength
    self.unit = unit
    self.plusSign = plusSign
    self.locale = locale
  }

  private var base: FloatingPointFormatStyle<Double> {
    FloatingPointFormatStyle<Double>(locale: locale).precision(.fractionLength(fractionLength))
  }

  public func format(_ value: Double) -> String {
    let scale = pow(10, Double(fractionLength))
    let rounded = (value * scale).rounded() / scale
    // -0 == 0: a value rounded to -0 is shown as 0
    let text = base.format(rounded == 0 ? 0 : rounded)
    return plusSign && rounded > 0 ? "+" + text : text
  }

  public var parseStrategy: Strategy { Strategy(unit: unit, locale: locale) }

  /// the value typed into a field that showed `value`, or nil when the
  /// text is what the field showed. the field shows the value rounded, and
  /// committing that unedited would round the setting. throws when the
  /// text is not a number
  public func edited(_ text: String, from value: Double) throws -> Double? {
    guard text != format(value) else { return nil }
    return try parseStrategy.parse(text)
  }

  public struct NotANumber: Error, Equatable {
    public let text: String
  }

  /// a number as people type it: a sign, digits in the locale's grouping
  /// and decimal mark, the field's unit, spaces between. anything else is
  /// refused whole. Foundation's parser read the longest valid prefix, so
  /// "0.71.5" set 0.71
  public struct Strategy: ParseStrategy {
    public let unit: String
    public let locale: Locale

    public func parse(_ text: String) throws -> Double {
      guard let value = read(text) else { throw NotANumber(text: text) }
      return value
    }

    private func read(_ text: String) -> Double? {
      var s = Substring(text).trimmingSpaces
      // the unit, as shown or as it is typed: º is option-0 on a US
      // keyboard and looks like °
      let unit = self.unit.trimmingCharacters(in: .whitespaces)
      if !unit.isEmpty {
        for spelling in [unit] + (unit == "°" ? ["º"] : []) + (unit == "µm" ? ["μm", "um"] : [])
        where s.count > spelling.count && s.lowercased().hasSuffix(spelling.lowercased()) {
          s = s.dropLast(spelling.count).trimmingSpaces
          break
        }
      }
      var negative = false
      if let sign = s.first, "+-\u{2212}".contains(sign) {
        negative = sign != "+"
        s = s.dropFirst().trimmingSpaces
      }
      let decimal = locale.decimalSeparator ?? "."
      let grouping = locale.groupingSeparator ?? ","
      let parts = s.components(separatedBy: decimal)
      guard parts.count <= 2 else { return nil }
      // grouping marks only between groups of three, as the field shows
      // them; a space groups too (fr writes a narrow no-break space)
      let groups = parts[0].components(separatedBy: CharacterSet(charactersIn: grouping).union(.whitespaces))
      let fraction = parts.count == 2 ? parts[1] : ""
      guard groups.dropFirst().allSatisfy({ $0.count == 3 }), !groups[0].isEmpty || groups.count == 1,
            (groups + [fraction]).allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
      let whole = groups.joined()
      guard !(whole + fraction).isEmpty,
            let value = Double((whole.isEmpty ? "0" : whole) + "." + (fraction.isEmpty ? "0" : fraction)) else { return nil }
      return negative ? -value : value
    }
  }
}

private extension Substring {
  var trimmingSpaces: Substring {
    let trimmed = drop { $0.isWhitespace }
    return trimmed[..<(trimmed.lastIndex { !$0.isWhitespace }.map(trimmed.index(after:)) ?? trimmed.startIndex)]
  }
}
