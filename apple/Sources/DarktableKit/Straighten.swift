import CoreGraphics
import Foundation

/// crop mode's angle: rotation (darktable's ashift module, its `rotation`
/// in degrees) shown as Lightroom's Angle, and the crop box kept inside
/// the rotated picture as the angle changes (design-adjust.md 4).
///
/// ashift runs before orientation (flip) and crop (iop_order.c:328-341):
/// its angle is in the sensor's orientation and turns the picture
/// counterclockwise as it grows (ashift.c _homography, step 2). shown, the
/// angle turns the picture clockwise as it grows, as Lightroom's does,
/// whatever the orientation; a mirroring orientation turns it the other
/// way, so it is negated there
public enum Straighten {
  /// ashift's module and the field crop mode sets
  public static let op = "ashift"
  public static let field = "rotation"

  /// Lightroom's Angle slider reaches this far either way
  public static let range: ClosedRange<Double> = -45...45

  /// the angle shown for ashift's `rotation` under an orientation
  public static func shown(_ rotation: Double, orientation: Orientation) -> Double {
    let s = orientation.mirrors ? rotation : -rotation
    // no -0 in the field
    return s == 0 ? 0 : s
  }

  /// ashift's `rotation` for an angle shown
  public static func stored(_ shown: Double, orientation: Orientation) -> Double {
    let s = orientation.mirrors ? shown : -shown
    return s == 0 ? 0 : s
  }

  /// how far a line drawn along a horizon (or an upright) must turn the
  /// picture, clockwise as shown, to make it level (or plumb): whichever
  /// of the two it is closer to. darktable's _calculate_straightening
  /// (ashift.c:4072-4115), in the canvas's image pixels, y down. nil for a
  /// line shorter than `shortest`, as darktable ignores one under 25 px
  public static func levelling(from a: CGPoint, to b: CGPoint, shortest: Double = 0) -> Double? {
    var dx = b.x - a.x, dy = b.y - a.y
    guard (dx * dx + dy * dy).squareRoot() >= max(shortest, 1e-9) else { return nil }
    if dx < 0 { dx = -dx; dy = -dy }
    // y down: a positive angle falls to the right, which a clockwise turn
    // brought about; turning back by it levels the line
    let angle = atan2(dy, dx) * 180 / .pi
    if angle > 45 { return 90 - angle }
    if angle < -45 { return -90 - angle }
    return -angle
  }

  /// the angle the picture with these corners is shown turned by,
  /// clockwise: its first edge's slope, within 45 degrees of an axis. of
  /// the angles a quarter turn apart that fit, the one nearest `near`
  public static func shownAngle(of image: [CGPoint], near: Double = 0) -> Double {
    guard image.count == 4 else { return 0 }
    let a = atan2(image[1].y - image[0].y, image[1].x - image[0].x) * 180 / .pi
    // within a quarter turn of `near`, about it
    let k = ((near - a) / 90).rounded()
    return a + 90 * k
  }

  /// crop mode's geometry as a frame of it shows it: the picture's
  /// corners, the crop's box and the image crop is given (CropFrame), and
  /// the angle shown then. what an angle drag works from, as a box drag
  /// works from the box it started with
  public struct Start: Equatable, Sendable {
    public var image: [CGPoint]
    public var box: CGRect
    public var bounds: CGRect
    public var angle: Double

    public init(image: [CGPoint], box: CGRect, bounds: CGRect, angle: Double) {
      (self.image, self.box, self.bounds, self.angle) = (image, box, bounds, angle)
    }

    /// from a frame of crop mode, with the box on the canvas, which a
    /// drag may have moved since; `near` is the angle the controls show
    public init(_ crop: CropFrame, box: CGRect? = nil, near: Double) {
      self.init(image: crop.image, box: box ?? crop.box, bounds: crop.bounds,
                angle: Straighten.shownAngle(of: crop.image, near: near))
    }
  }

  /// what turning to `angle` makes of the crop: the picture's corners and
  /// the image crop is given as the engine will lay them out, and the box,
  /// which keeps its shape and its place in the picture, made smaller
  /// where it would leave the picture, as Lightroom's crop does while its
  /// angle changes. the picture turns about its middle (ashift.c
  /// _homography, step 2) and the image crop is given grows to hold it
  public struct Turned: Equatable, Sendable {
    public var image: [CGPoint]
    public var bounds: CGRect
    public var box: CGRect

    /// crop's params cx, cy, cw, ch: the box's edges in fractions of the
    /// image crop is given
    public var params: [String: Double] {
      let b = bounds
      func fx(_ x: Double) -> Double { min(max((x - b.minX) / b.width, 0), 1) }
      func fy(_ y: Double) -> Double { min(max((y - b.minY) / b.height, 0), 1) }
      return ["cx": fx(box.minX), "cy": fy(box.minY), "cw": fx(box.maxX), "ch": fy(box.maxY)]
    }
  }

  /// how far inside the picture's edges the box stays once it is turned:
  /// the edge's pixels are part empty, blended with the empty corners
  public static let margin = 1.0

  public static func turned(_ start: Start, to angle: Double) -> Turned {
    let d = (angle - start.angle) * .pi / 180
    let c = centroid(start.image)
    let (cs, sn) = (cos(d), sin(d))
    // clockwise as shown, y down
    func turn(_ p: CGPoint) -> CGPoint {
      let x = p.x - c.x, y = p.y - c.y
      return CGPoint(x: c.x + x * cs - y * sn, y: c.y + x * sn + y * cs)
    }
    let image = start.image.map(turn)
    // the image crop is given grows and shrinks with the picture's
    // extent; whatever lies around the picture in it (enlargecanvas)
    // stays
    let was = extent(start.image), now = extent(image)
    let bounds = CGRect(x: start.bounds.minX + now.minX - was.minX, y: start.bounds.minY + now.minY - was.minY,
                        width: start.bounds.width + now.width - was.width,
                        height: start.bounds.height + now.height - was.height)
    let level = abs(angle.remainder(dividingBy: 90)) < 1e-6
    let inside = level ? image : inset(image, by: margin)
    let center = turn(CGPoint(x: start.box.midX, y: start.box.midY))
    var box = fitted(start.box.size, at: center, in: inside)
    if box == nil { box = fitted(start.box.size, at: centroid(inside), in: inside) }
    let fit = (box ?? CGRect(origin: centroid(inside), size: .zero)).intersection(bounds)
    return Turned(image: image, bounds: bounds, box: fit.isNull ? .zero : fit)
  }

  /// what a box dragged on the canvas is kept inside, as Lightroom's
  /// Constrain to Image: the picture's corners moved in as the angle's
  /// box is (`margin`). nil while the picture is level: then the bounds
  /// hold the box, and any room enlargecanvas added stays open to it
  public static func picture(_ image: [CGPoint]) -> [CGPoint]? {
    guard image.count == 4 else { return nil }
    let level = image.indices.allSatisfy { i in
      let a = image[i], b = image[(i + 1) % 4]
      return abs(a.x - b.x) < 1e-3 || abs(a.y - b.y) < 1e-3
    }
    return level ? nil : inset(image, by: margin)
  }

  /// the largest rectangle of `size`'s shape, no larger than it, centered
  /// at `center`, inside the convex polygon `polygon`. nil if the center
  /// lies outside it
  public static func fitted(_ size: CGSize, at center: CGPoint, in polygon: [CGPoint]) -> CGRect? {
    let n = polygon.count
    guard n >= 3, size.width > 0, size.height > 0 else { return nil }
    let o = centroid(polygon)
    var scale = 1.0
    let corners = [(1.0, 1.0), (1.0, -1.0), (-1.0, 1.0), (-1.0, -1.0)].map {
      CGVector(dx: $0.0 * size.width / 2, dy: $0.1 * size.height / 2)
    }
    for i in 0..<n {
      let a = polygon[i], b = polygon[(i + 1) % n]
      // the edge's normal, pointing away from the middle
      var nx = b.y - a.y, ny = -(b.x - a.x)
      if nx * (o.x - a.x) + ny * (o.y - a.y) > 0 { nx = -nx; ny = -ny }
      let depth = nx * (center.x - a.x) + ny * (center.y - a.y)
      if depth > 1e-9 { return nil }
      for d in corners {
        let reach = nx * d.dx + ny * d.dy
        if reach > 0 { scale = min(scale, -depth / reach) }
      }
    }
    let w = size.width * max(scale, 0), h = size.height * max(scale, 0)
    return CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
  }

  static func centroid(_ points: [CGPoint]) -> CGPoint {
    guard !points.isEmpty else { return .zero }
    let n = Double(points.count)
    return CGPoint(x: points.map(\.x).reduce(0, +) / n, y: points.map(\.y).reduce(0, +) / n)
  }

  static func extent(_ points: [CGPoint]) -> CGRect {
    let xs = points.map(\.x), ys = points.map(\.y)
    guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return .null }
    return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }

  /// a convex polygon with each edge moved `by` toward its middle: for a
  /// parallelogram, as a turned rectangle is, its corners moved along the
  /// diagonals
  static func inset(_ polygon: [CGPoint], by m: Double) -> [CGPoint] {
    let n = polygon.count
    guard n >= 3 else { return polygon }
    let o = centroid(polygon)
    // each edge as a point and an inward normal
    var lines: [(p: CGPoint, n: CGVector)] = []
    for i in 0..<n {
      let a = polygon[i], b = polygon[(i + 1) % n]
      var nx = -(b.y - a.y), ny = b.x - a.x
      let len = (nx * nx + ny * ny).squareRoot()
      guard len > 0 else { return polygon }
      nx /= len; ny /= len
      if nx * (o.x - a.x) + ny * (o.y - a.y) < 0 { nx = -nx; ny = -ny }
      lines.append((CGPoint(x: a.x + nx * m, y: a.y + ny * m), CGVector(dx: nx, dy: ny)))
    }
    // each corner where the moved edges either side of it meet
    return (0..<n).map { i in
      let l1 = lines[(i + n - 1) % n], l2 = lines[i]
      // direction of each line: along the edge
      let d1 = CGVector(dx: l1.n.dy, dy: -l1.n.dx), d2 = CGVector(dx: l2.n.dy, dy: -l2.n.dx)
      let den = d1.dx * d2.dy - d1.dy * d2.dx
      guard abs(den) > 1e-12 else { return polygon[i] }
      let t = ((l2.p.x - l1.p.x) * d2.dy - (l2.p.y - l1.p.y) * d2.dx) / den
      return CGPoint(x: l1.p.x + d1.dx * t, y: l1.p.y + d1.dy * t)
    }
  }
}

extension Orientation {
  /// the orientation mirrors the image: each of its three bits is a
  /// mirror (flip.c distort_transform), and two make a turn
  public var mirrors: Bool { rawValue.nonzeroBitCount % 2 == 1 }
}
