import Foundation

/// contrast between two colors as WCAG 2.x measures it: the ratio of their
/// relative luminances, each plus 0.05 for flare, from 1:1 to 21:1. the
/// contrast checks of the app's text and controls use it on pixels read
/// from screenshots (apple/scripts/contrast)
public enum Contrast {
  /// an sRGB color, each component 0...1
  public struct RGB: Equatable, Hashable, Sendable, CustomStringConvertible {
    public var r, g, b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) { (self.r, self.g, self.b) = (r, g, b) }
    public init(white: Double) { self.init(white, white, white) }
    /// from 8-bit components
    public init(bytes r: UInt8, _ g: UInt8, _ b: UInt8) {
      self.init(Double(r) / 255, Double(g) / 255, Double(b) / 255)
    }
    public init?(hex: String) {
      let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
      guard digits.count == 6, let v = UInt32(digits, radix: 16) else { return nil }
      self.init(bytes: UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff))
    }
    public var description: String {
      func byte(_ c: Double) -> Int { Int((min(max(c, 0), 1) * 255).rounded()) }
      return String(format: "#%02x%02x%02x", byte(r), byte(g), byte(b))
    }
  }

  /// the minimums WCAG 2.x level AA asks for
  public enum Target: Double, Sendable {
    /// text below 18 pt, or 14 pt bold
    case text = 4.5
    /// large text, and what is not text: control boundaries, icons, focus
    /// rings, graphs
    case large = 3
  }

  /// relative luminance, 0 for black and 1 for white. WCAG 2.x linearizes
  /// below 0.03928; sRGB's own threshold, 0.04045, which WCAG's note now
  /// gives, differs from it by less than one 8-bit code
  public static func luminance(_ c: RGB) -> Double {
    func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
  }

  public static func ratio(_ a: RGB, _ b: RGB) -> Double {
    ratio(luminance: luminance(a), luminance(b))
  }

  /// `color` at `alpha` over `background`, blended in sRGB values as
  /// AppKit and SwiftUI blend by default, not in linear light
  public static func over(_ color: RGB, alpha: Double, _ background: RGB) -> RGB {
    RGB(color.r * alpha + background.r * (1 - alpha),
        color.g * alpha + background.g * (1 - alpha),
        color.b * alpha + background.b * (1 - alpha))
  }

  /// the least opacity at which `color` drawn over `background` reaches
  /// `target`, never less than `alpha`, the color's own: a system color
  /// made just strong enough. nil if it falls short even opaque
  public static func alpha(reaching target: Double, color: RGB, alpha: Double = 0, over background: RGB) -> Double? {
    func meets(_ a: Double) -> Bool { ratio(over(color, alpha: a, background), background) >= target }
    if meets(alpha) { return alpha }
    guard meets(1) else { return nil }
    // blending moves each component, so luminance, monotonically away
    // from the background's
    var (lo, hi) = (alpha, 1.0)
    for _ in 0..<40 {
      let mid = (lo + hi) / 2
      if meets(mid) { hi = mid } else { lo = mid }
    }
    return hi
  }

  /// luminance of linear-light components, as the canvas blends: it
  /// draws in extended linear sRGB
  public static func linearLuminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
    0.2126 * r + 0.7152 * g + 0.0722 * b
  }

  /// contrast between two luminances
  public static func ratio(luminance a: Double, _ b: Double) -> Double {
    (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }

  /// what a region of a screenshot holds: its background, the color drawn
  /// on it that differs from it most, and their contrast
  public struct Sample: Sendable {
    public var background: RGB
    public var foreground: RGB
    public var ratio: Double
  }

  /// the background is the region's most common color. the foreground is
  /// the color furthest from it in contrast that at least `minCount`
  /// pixels share: antialiasing blends a glyph's edges into the
  /// background, but the inside of a stroke at 2x is the text's own color,
  /// and a stray pixel or two (a neighbor's edge) is not text
  public static func sample(_ pixels: [RGB], minCount: Int = 4) -> Sample? {
    // quantized to 8 bits, as screenshots are
    var counts: [RGB: Int] = [:]
    for p in pixels {
      counts[RGB(bytes: byte(p.r), byte(p.g), byte(p.b)), default: 0] += 1
    }
    guard let background = counts.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key.description > $1.key.description })?.key
    else { return nil }
    let candidates = counts.filter { $0.value >= minCount && $0.key != background }.map(\.key)
    guard let foreground = candidates.max(by: { ratio($0, background) < ratio($1, background) }) else {
      return Sample(background: background, foreground: background, ratio: 1)
    }
    return Sample(background: background, foreground: foreground, ratio: ratio(foreground, background))
  }

  private static func byte(_ v: Double) -> UInt8 { UInt8((min(max(v, 0), 1) * 255).rounded()) }
}
