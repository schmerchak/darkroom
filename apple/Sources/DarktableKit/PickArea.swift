import CoreGraphics

/// an area picked on the canvas for a module to measure, as darktable's
/// color pickers pick theirs: drawn as a thin outline, light inside dark
/// so it shows on any image, and in gray: a color would bias how the
/// image's own colors are judged
public enum PickOutline {
  /// linear sRGB with alpha. while the area is being drawn
  public static let light: SIMD4<Float> = [1, 1, 1, 0.9]
  public static let dark: SIMD4<Float> = [0, 0, 0, 0.6]
  /// an area picked before, shown while its module is open: fainter
  public static let faintLight: SIMD4<Float> = [1, 1, 1, 0.45]
  public static let faintDark: SIMD4<Float> = [0, 0, 0, 0.3]

  /// the four bars of a rectangle's outline, `width` wide, inside `r`
  public static func bars(_ r: CGRect, width: CGFloat) -> [CGRect] {
    let w = min(width, r.width / 2), h = min(width, r.height / 2)
    return [
      CGRect(x: r.minX, y: r.minY, width: r.width, height: h),
      CGRect(x: r.minX, y: r.maxY - h, width: r.width, height: h),
      CGRect(x: r.minX, y: r.minY + h, width: w, height: r.height - 2 * h),
      CGRect(x: r.maxX - w, y: r.minY + h, width: w, height: r.height - 2 * h),
    ]
  }
}
