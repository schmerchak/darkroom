import Foundation

/// the gray around the image on the canvas: View > Background. the grays
/// are spaced by lightness, CIE L*, as photo apps define a middle gray, so
/// that each looks a step from the next. the canvas is drawn in linear
/// sRGB, so each is kept as the linear value of its L*, the value the
/// image's own pixels are in: the same gray then fills the canvas and
/// blends with the image's edges (CanvasShader.fimage). equal channels: a
/// tint here shifts how the photo's colors are judged
public enum CanvasBackground: String, CaseIterable, Identifiable, Sendable {
  /// the gray the canvas has always had, linear 0.11 (L* 39.6, sRGB 93)
  case standard = "default"
  case black
  /// L* 20, sRGB 48
  case darkGray
  /// L* 50, sRGB 119
  case middleGray
  /// L* 80, sRGB 198
  case lightGray
  case white

  public var id: Self { self }

  public var title: String {
    switch self {
    case .standard: "Default"
    case .black: "Black"
    case .darkGray: "Dark Gray"
    case .middleGray: "Middle Gray (50%)"
    case .lightGray: "Light Gray"
    case .white: "White"
    }
  }

  /// relative luminance, 0...1, in the canvas's linear sRGB
  public var linear: Float {
    switch self {
    case .standard: 0.11
    case .black: 0
    case .white: 1
    case .darkGray: Self.luminance(lightness: 20)
    case .middleGray: Self.luminance(lightness: 50)
    case .lightGray: Self.luminance(lightness: 80)
    }
  }

  /// as the shader and the pass's clear color take it, opaque
  public var rgba: SIMD4<Float> { [linear, linear, linear, 1] }

  /// CIE L*, 0...100
  public var lightness: Double {
    let y = Double(linear)
    return y > 216.0 / 24389 ? 116 * cbrt(y) - 16 : y * 24389 / 27
  }

  /// the 8-bit sRGB code it shows as
  public var srgb8: Int {
    let y = Double(linear)
    let v = y <= 0.0031308 ? 12.92 * y : 1.055 * pow(y, 1 / 2.4) - 0.055
    return Int((v * 255).rounded())
  }

  /// Y from L* (CIE 1976)
  static func luminance(lightness l: Float) -> Float {
    l > 8 ? pow((l + 16) / 116, 3) : l * 27 / 24389
  }
}
