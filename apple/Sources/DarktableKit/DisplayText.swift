import Foundation

/// darktable's interface strings, as the app shows them. darktable writes
/// them in lowercase and capitalizes at display time; this app uses
/// sentence case throughout
public enum DisplayText {
  // whole lowercase words only: "label" keeps its "lab"
  private static let acronyms: [String: String] = [
    "cmy": "CMY", "cmyk": "CMYK", "ev": "EV", "hsl": "HSL", "hsv": "HSV",
    "icc": "ICC", "iso": "ISO", "jzazbz": "JzAzBz", "lab": "Lab", "lut": "LUT",
    "rgb": "RGB", "rgba": "RGBA", "srgb": "sRGB", "xyz": "XYZ",
  ]

  /// the first letter in capitals, acronyms in theirs, and every other
  /// letter as darktable wrote it. localizedCapitalized would turn "AgX"
  /// into "Agx" and "rgb" into "Rgb"
  public static func sentence(_ text: String) -> String { capitalizing(text) { _, isFirst in isFirst } }

  // short words a title leaves in lowercase, except as its first word
  private static let minor: Set<String> = ["a", "an", "and", "as", "at", "by", "for", "in", "of", "on", "or", "the", "to"]

  /// title case, as menu items are written: "Undo Color Balance RGB".
  /// acronyms and darktable's own capitals stay as in sentence(_:)
  public static func title(_ text: String) -> String {
    capitalizing(text) { word, isFirst in isFirst || !minor.contains(word) }
  }

  // a word with capitals of its own, an acronym or a name such as sRGB,
  // keeps its case
  private static func capitalizing(_ text: String, where capitalizes: (_ word: String, _ isFirst: Bool) -> Bool) -> String {
    var out = ""
    var word = ""
    func flush() {
      if let acronym = acronyms[word] {
        out += acronym
      } else if let first = word.first, !word.contains(where: \.isUppercase),
                capitalizes(word, out.allSatisfy { !$0.isLetter }) {
        out += first.uppercased() + word.dropFirst()
      } else {
        out += word
      }
      word = ""
    }
    for c in text {
      if c.isLetter || c.isNumber { word.append(c) } else { flush(); out.append(c) }
    }
    flush()
    return out
  }
}

extension String {
  /// a command's undo step: "Move to Trash (12 Photos)"
  func undoing(_ photos: Int) -> String { photos > 1 ? "\(self) (\(photos.formatted()) Photos)" : self }
}

extension Int {
  /// "1 photo", "312 photos"
  public var photos: String { self == 1 ? "1 photo" : "\(formatted()) photos" }
  public var files: String { self == 1 ? "1 file" : "\(formatted()) files" }
}
