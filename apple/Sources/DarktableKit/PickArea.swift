import CoreGraphics

/// an area picked on the canvas for a module to measure, as darktable's
/// color pickers pick theirs: drawn as a thin outline, light inside dark
/// so it shows on any image, and in gray: a color would bias how the
/// image's own colors are judged
public enum PickOutline {
  /// linear sRGB with alpha. one line or the other stands out at 3:1 or
  /// more on any gray, as WCAG asks of graphics: at 60% the dark line left
  /// 2.2:1 on light midtones
  public static let light: SIMD4<Float> = [1, 1, 1, 0.9]
  public static let dark: SIMD4<Float> = [0, 0, 0, 0.8]
  /// the length of a dash, in points, for an area picked before, shown
  /// while its module is open. dashed rather than faded: faded enough to
  /// tell apart, it no longer showed on light parts of the image
  public static let dash: CGFloat = 4

  /// what the canvas's foutline shader draws with, laid out as its
  /// OutlineStyle. `dash` in device pixels, 0 for a solid outline
  public struct Style {
    public var light = PickOutline.light
    public var dark = PickOutline.dark
    public var dash: Float
    private var pad: (Float, Float, Float) = (0, 0, 0)

    public init(dash: Float) { self.dash = dash }
  }

  /// the outline of `r`, `width` wide each way: the four bars of the dark
  /// line outside `r`, then the four of the light line inside it. `r` is
  /// where the area lies on the canvas, at any fraction of a pixel
  public static func rings(_ r: CGRect, width: CGFloat) -> [CGRect] {
    bars(r.insetBy(dx: -width, dy: -width), width: width) + bars(r, width: width)
  }

  /// how much of the pixel at (x, y), the square from (x, y) to (x+1,
  /// y+1), `bar` covers, with dashes and gaps `dash` long along its longer
  /// side, as bars(dash:) cuts them. as foutline
  public static func coverage(_ bar: CGRect, dash: CGFloat, x: Int, y: Int) -> CGFloat {
    let lo = CGPoint(x: max(CGFloat(x), bar.minX), y: max(CGFloat(y), bar.minY))
    let hi = CGPoint(x: min(CGFloat(x + 1), bar.maxX), y: min(CGFloat(y + 1), bar.maxY))
    guard hi.x > lo.x, hi.y > lo.y else { return 0 }
    var o = CGSize(width: hi.x - lo.x, height: hi.y - lo.y)
    if dash > 0 {
      func dashed(_ t: CGFloat) -> CGFloat {
        (t / (2 * dash)).rounded(.down) * dash + min(t.truncatingRemainder(dividingBy: 2 * dash), dash)
      }
      if bar.width >= bar.height {
        o.width = dashed(hi.x - bar.minX) - dashed(lo.x - bar.minX)
      } else {
        o.height = dashed(hi.y - bar.minY) - dashed(lo.y - bar.minY)
      }
    }
    return o.width * o.height
  }

  /// the color, straight alpha, foutline gives the pixel at (x, y) for
  /// rings() and a style
  public static func shade(_ rings: [CGRect], _ style: Style, x: Int, y: Int) -> SIMD4<Float> {
    var cover: [Float] = [0, 0]
    for (i, bar) in rings.enumerated() {
      cover[i / 4] += Float(coverage(bar, dash: CGFloat(style.dash), x: x, y: y))
    }
    let a = style.dark.w * cover[0] + style.light.w * cover[1]
    guard a > 0 else { return .zero }
    let dark = SIMD3(style.dark.x, style.dark.y, style.dark.z) * style.dark.w * cover[0]
    let light = SIMD3(style.light.x, style.light.y, style.light.z) * style.light.w * cover[1]
    let rgb = (dark + light) / a
    return SIMD4(rgb.x, rgb.y, rgb.z, a)
  }

  /// the four bars of a rectangle's outline, `width` wide, inside `r`;
  /// with `dash`, each cut into dashes and gaps that long, starting with a
  /// dash at each corner
  public static func bars(_ r: CGRect, width: CGFloat, dash: CGFloat? = nil) -> [CGRect] {
    let w = min(width, r.width / 2), h = min(width, r.height / 2)
    let sides = [
      CGRect(x: r.minX, y: r.minY, width: r.width, height: h),
      CGRect(x: r.minX, y: r.maxY - h, width: r.width, height: h),
      CGRect(x: r.minX, y: r.minY + h, width: w, height: r.height - 2 * h),
      CGRect(x: r.maxX - w, y: r.minY + h, width: w, height: r.height - 2 * h),
    ]
    guard let dash, dash > 0 else { return sides }
    return sides.flatMap { side -> [CGRect] in
      let horizontal = side.width >= side.height
      let length = horizontal ? side.width : side.height
      var out: [CGRect] = []
      var at: CGFloat = 0
      while at < length {
        let piece = min(dash, length - at)
        out.append(horizontal ? CGRect(x: side.minX + at, y: side.minY, width: piece, height: side.height)
                              : CGRect(x: side.minX, y: side.minY + at, width: side.width, height: piece))
        at += 2 * dash
      }
      return out
    }
  }
}
