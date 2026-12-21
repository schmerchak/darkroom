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
  public static func sentence(_ text: String) -> String {
    var out = ""
    var word = ""
    func flush() {
      if let acronym = acronyms[word] {
        out += acronym
      } else if out.allSatisfy({ !$0.isLetter }), let first = word.first {
        // the first word: an acronym there keeps its own case, as in sRGB
        out += first.uppercased() + word.dropFirst()
      } else {
        out += word
      }
      word = ""
    }
    for c in text {
      if c.isLetter { word.append(c) } else { flush(); out.append(c) }
    }
    flush()
    return out
  }
}
