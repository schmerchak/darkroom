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
