import CoreGraphics

/// what crop mode draws over the uncropped image, as Lightroom's crop
/// tool shows it: the image outside the box dimmed, a thin outline, a
/// handle at each corner and in the middle of each edge, and the thirds
/// while the box is dragged (design-adjust.md 4). every piece is a
/// rectangle, less a hole, in canvas device pixels, drawn by the canvas's
/// frect shader at the exact fraction of each pixel it covers, so the box
/// sits where the image's pixels do, off the pixel grid as the image is
/// (F43, F44)
public enum CropOverlay {
  /// one rectangle drawn: laid out as frect's RectStyle. rect and hole are
  /// left, top, right, bottom; color is linear sRGB, straight alpha
  public struct Element: Equatable {
    public var rect: SIMD4<Float>
    public var hole: SIMD4<Float>
    public var color: SIMD4<Float>

    public init(_ rect: CGRect, hole: CGRect? = nil, color: SIMD4<Float>) {
      self.rect = Self.edges(rect)
      // no hole: an empty one
      self.hole = hole.map(Self.edges) ?? .zero
      self.color = color
    }

    static func edges(_ r: CGRect) -> SIMD4<Float> {
      SIMD4(Float(r.minX), Float(r.minY), Float(r.maxX), Float(r.maxY))
    }

    /// where it is drawn: the rectangle and the pixels its edges touch
    public var quad: CGRect {
      CGRect(x: Double(rect.x), y: Double(rect.y), width: Double(rect.z - rect.x), height: Double(rect.w - rect.y))
        .insetBy(dx: -1, dy: -1)
    }
  }

  /// how dark the image outside the box is made: about 60% darker as
  /// seen (design-adjust.md 4). the canvas blends in linear light, where
  /// 0.6 left the image only about a third darker in sRGB; 0.4^2.2 of the
  /// light is kept instead
  public static let dim: SIMD4<Float> = [0, 0, 0, 0.87]
  static let light: SIMD4<Float> = [1, 1, 1, 0.95]
  static let shadow: SIMD4<Float> = [0, 0, 0, 0.6]
  static let grid: SIMD4<Float> = [1, 1, 1, 0.45]

  /// the pieces for `box` in `bounds` (the image), both on the canvas.
  /// `point` is a point in device pixels; `dragging` adds the thirds
  public static func elements(box: CGRect, bounds: CGRect, point: CGFloat, dragging: Bool) -> [Element] {
    var out = [Element(bounds, hole: box, color: dim)]
    if dragging {
      let w = max(1, point / 2)
      let (xs, ys) = CropBox.thirds(box)
      for x in xs { out.append(Element(CGRect(x: x - w / 2, y: box.minY, width: w, height: box.height), color: grid)) }
      for y in ys { out.append(Element(CGRect(x: box.minX, y: y - w / 2, width: box.width, height: w), color: grid)) }
    }
    // the outline and handles lie just inside the box: outside it they
    // fell off the canvas where the box meets an image that fills it. a
    // darker line around them shows them on white
    let pieces = PickOutline.bars(box, width: point) + handles(box, point: point)
    for r in pieces { out.append(Element(r.insetBy(dx: -point, dy: -point), hole: r, color: shadow)) }
    for r in pieces { out.append(Element(r, color: light)) }
    return out
  }

  /// Lightroom's handles: an L in each corner and a bar in the middle of
  /// each edge, 3 points thick, inside the box. shorter on a small box
  public static func handles(_ box: CGRect, point: CGFloat) -> [CGRect] {
    let t = min(3 * point, box.width / 4, box.height / 4)
    let l = min(20 * point, box.width / 3, box.height / 3)
    let (x0, y0, x1, y1) = (box.minX, box.minY, box.maxX, box.maxY)
    return [
      // corners: the bar along the top or bottom covers the corner
      CGRect(x: x0, y: y0, width: l, height: t), CGRect(x: x0, y: y0 + t, width: t, height: l - t),
      CGRect(x: x1 - l, y: y0, width: l, height: t), CGRect(x: x1 - t, y: y0 + t, width: t, height: l - t),
      CGRect(x: x0, y: y1 - t, width: l, height: t), CGRect(x: x0, y: y1 - l, width: t, height: l - t),
      CGRect(x: x1 - l, y: y1 - t, width: l, height: t), CGRect(x: x1 - t, y: y1 - l, width: t, height: l - t),
      // edges
      CGRect(x: box.midX - l / 2, y: y0, width: l, height: t),
      CGRect(x: box.midX - l / 2, y: y1 - t, width: l, height: t),
      CGRect(x: x0, y: box.midY - l / 2, width: t, height: l),
      CGRect(x: x1 - t, y: box.midY - l / 2, width: t, height: l),
    ]
  }

  /// how much of the pixel at (x, y) `r` covers, given as frect's edges
  static func cover(_ r: SIMD4<Float>, x: Int, y: Int) -> Float {
    let w = min(Float(x + 1), r.z) - max(Float(x), r.x)
    let h = min(Float(y + 1), r.w) - max(Float(y), r.y)
    return max(w, 0) * max(h, 0)
  }

  /// the color, straight alpha, frect gives the pixel at (x, y)
  public static func shade(_ e: Element, x: Int, y: Int) -> SIMD4<Float> {
    let a = e.color.w * max(cover(e.rect, x: x, y: y) - cover(e.hole, x: x, y: y), 0)
    return SIMD4(e.color.x, e.color.y, e.color.z, a)
  }
}
