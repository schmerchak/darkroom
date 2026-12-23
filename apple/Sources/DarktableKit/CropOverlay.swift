import CoreGraphics
import simd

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
  /// `point` is a point in device pixels; `dragging` adds `guide`'s
  /// lines, `fine` a fine grid in their place, as Lightroom's while the
  /// angle changes
  public static func elements(box: CGRect, bounds: CGRect, point: CGFloat, dragging: Bool,
                              fine: Bool = false, guide: CropGuide = .thirds) -> [Element] {
    var out = [Element(bounds, hole: box, color: dim)]
    if fine || dragging {
      let w = max(1, point / 2)
      let (xs, ys) = fine ? fineGrid(box) : guide.lines(box)
      // a grid's many lines fainter than a few
      let color = fine || guide == .grid ? fineColor : grid
      for x in xs { out.append(Element(CGRect(x: x - w / 2, y: box.minY, width: w, height: box.height), color: color)) }
      for y in ys { out.append(Element(CGRect(x: box.minX, y: y - w / 2, width: box.width, height: w), color: color)) }
    }
    // the outline lies just inside the box and the handles across its
    // line: crop mode fits the image with room around it (CanvasZoom
    // insets), so they stay on the canvas. a darker line around them
    // shows them on white
    let pieces = PickOutline.bars(box, width: point) + handles(box, point: point)
    for r in pieces { out.append(Element(r.insetBy(dx: -point, dy: -point), hole: r, color: shadow)) }
    for r in pieces { out.append(Element(r, color: light)) }
    return out
  }

  static let fineColor: SIMD4<Float> = [1, 1, 1, 0.3]

  /// a grid of square cells, `cells` across the box's shorter side, laid
  /// out from its middle: what a horizon is lined up against
  public static func fineGrid(_ box: CGRect, cells: Int = 8) -> (vertical: [Double], horizontal: [Double]) {
    let side = min(box.width, box.height)
    guard side > 0, cells > 0 else { return ([], []) }
    let step = side / Double(cells)
    func lines(_ lo: Double, _ hi: Double) -> [Double] {
      let mid = (lo + hi) / 2
      let n = Int(((hi - lo) / 2 / step).rounded(.down))
      return (-n...n).map { mid + Double($0) * step }.filter { $0 > lo + step / 4 && $0 < hi - step / 4 }
    }
    return (lines(box.minX, box.maxX), lines(box.minY, box.maxY))
  }

  /// a line segment drawn over the canvas, round at its ends: laid out as
  /// fline's LineStyle. ends are x0, y0, x1, y1 in canvas device pixels;
  /// color is linear sRGB, straight alpha
  public struct Line: Equatable {
    public var ends: SIMD4<Float>
    public var color: SIMD4<Float>
    public var width: Float

    public init(from a: CGPoint, to b: CGPoint, width: CGFloat, color: SIMD4<Float>) {
      ends = SIMD4(Float(a.x), Float(a.y), Float(b.x), Float(b.y))
      self.color = color
      self.width = Float(width)
    }

    /// where it is drawn: around both ends, as wide as it is
    public var quad: CGRect {
      let r = Double(width) / 2 + 1
      return CGRect(x: Double(min(ends.x, ends.z)) - r, y: Double(min(ends.y, ends.w)) - r,
                    width: Double(abs(ends.z - ends.x)) + 2 * r, height: Double(abs(ends.w - ends.y)) + 2 * r)
    }

    /// the color, straight alpha, fline gives the pixel at (x, y): its
    /// center's distance from the segment, against half the width
    public func shade(x: Int, y: Int) -> SIMD4<Float> {
      let p = SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5)
      let a = SIMD2(ends.x, ends.y), b = SIMD2(ends.z, ends.w)
      let ab = b - a
      let len2 = simd_dot(ab, ab)
      let t = len2 > 0 ? min(max(simd_dot(p - a, ab) / len2, 0), 1) : 0
      let d = simd_length(p - (a + t * ab))
      let cover = min(max(width / 2 + 0.5 - d, 0), 1)
      return SIMD4(color.x, color.y, color.z, color.w * cover)
    }
  }

  /// the straighten tool's line, from where it was pressed to the pointer,
  /// with a ring at each end as darktable draws it (ashift.c:4276-4296):
  /// a dark line under a light one, so it shows on any picture
  public static func straightenLine(from a: CGPoint, to b: CGPoint, point: CGFloat) -> [Line] {
    [Line(from: a, to: b, width: 3 * point, color: shadow),
     Line(from: a, to: a, width: 8 * point, color: shadow),
     Line(from: b, to: b, width: 8 * point, color: shadow),
     Line(from: a, to: a, width: 5 * point, color: light),
     Line(from: b, to: b, width: 5 * point, color: light),
     Line(from: a, to: b, width: 1.5 * point, color: light)]
  }

  /// Lightroom's handles: an L in each corner and a bar in the middle of
  /// each edge, 3 points thick, centered on the box's line. shorter on a
  /// small box
  public static func handles(_ box: CGRect, point: CGFloat) -> [CGRect] {
    let t = min(3 * point, box.width / 4, box.height / 4)
    let l = min(20 * point, box.width / 3, box.height / 3)
    let h = t / 2
    let (x0, y0, x1, y1) = (box.minX, box.minY, box.maxX, box.maxY)
    return [
      // corners: the bar along the top or bottom covers the corner
      CGRect(x: x0 - h, y: y0 - h, width: l + h, height: t), CGRect(x: x0 - h, y: y0 + h, width: t, height: l - h),
      CGRect(x: x1 - l, y: y0 - h, width: l + h, height: t), CGRect(x: x1 - h, y: y0 + h, width: t, height: l - h),
      CGRect(x: x0 - h, y: y1 - h, width: l + h, height: t), CGRect(x: x0 - h, y: y1 - l, width: t, height: l - h),
      CGRect(x: x1 - l, y: y1 - h, width: l + h, height: t), CGRect(x: x1 - h, y: y1 - l, width: t, height: l - h),
      // edges
      CGRect(x: box.midX - l / 2, y: y0 - h, width: l, height: t),
      CGRect(x: box.midX - l / 2, y: y1 - h, width: l, height: t),
      CGRect(x: x0 - h, y: box.midY - l / 2, width: t, height: l),
      CGRect(x: x1 - h, y: box.midY - l / 2, width: t, height: l),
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
