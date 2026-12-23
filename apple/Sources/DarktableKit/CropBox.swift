import CoreGraphics

/// the crop box as it is dragged on the canvas in crop mode, in image
/// pixels (CropFrame's coordinates): darktable's crop GUI (crop.c
/// _gui_get_grab, mouse_moved, _aspect_apply) with the box in pixels
/// rather than fractions of the image. each drag is worked out from the
/// box it started from and how far the pointer has gone, which is what
/// darktable's handle offsets amount to
public enum CropBox {
  /// what a press takes hold of: one edge, a corner (two), or the whole
  /// box to move it (crop.c GRAB_*)
  public struct Grab: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let left = Grab(rawValue: 1)
    public static let top = Grab(rawValue: 2)
    public static let right = Grab(rawValue: 4)
    public static let bottom = Grab(rawValue: 8)
    public static let move: Grab = [.left, .top, .right, .bottom]
  }

  /// how far from an edge a press still takes it, in image pixels
  public struct Reach: Sendable {
    public var outside: Double
    public var inside: Double
    public init(outside: Double, inside: Double) {
      self.outside = outside
      self.inside = inside
    }
  }

  /// crop.c MIN_CROP_SIZE: the box is at least 1% of the image each way
  public static let minFraction = 0.01

  /// what a press at `p` takes hold of, nil for nothing. as
  /// _gui_get_grab (crop.c:1535-1568), except that an edge reaches a
  /// little outside the box as well, as Lightroom's handles do, and
  /// inside at most a third of the box, so a small box can still be moved
  public static func grab(at p: CGPoint, box: CGRect, reach: Reach) -> Grab? {
    let outer = box.insetBy(dx: -reach.outside, dy: -reach.outside)
    guard p.x >= outer.minX, p.x <= outer.maxX, p.y >= outer.minY, p.y <= outer.maxY else { return nil }
    let ix = min(reach.inside, box.width / 3), iy = min(reach.inside, box.height / 3)
    var grab: Grab = []
    if p.x < box.minX + ix { grab.insert(.left) } else if p.x > box.maxX - ix { grab.insert(.right) }
    if p.y < box.minY + iy { grab.insert(.top) } else if p.y > box.maxY - iy { grab.insert(.bottom) }
    return grab.isEmpty ? .move : grab
  }

  /// the box `start` with what `grab` holds moved by `d`, kept in
  /// `bounds`. `ratio`, the width over the height, holds its shape;
  /// `aboutCenter` (Option) moves the opposite side the other way.
  /// crop.c mouse_moved (1764-1860), then _aspect_apply
  public static func dragged(_ grab: Grab, start: CGRect, by d: CGVector, bounds: CGRect,
                             ratio: Double? = nil, aboutCenter: Bool = false) -> CGRect {
    if grab == .move {
      return CGRect(x: min(bounds.maxX - start.width, max(bounds.minX, start.minX + d.dx)),
                    y: min(bounds.maxY - start.height, max(bounds.minY, start.minY + d.dy)),
                    width: start.width, height: start.height)
    }
    let minW = bounds.width * minFraction, minH = bounds.height * minFraction
    if aboutCenter, let ratio, ratio > 0 {
      return scaledAboutCenter(grab, start: start, by: d, bounds: bounds, minSize: CGSize(width: minW, height: minH))
        .fitted(ratio: ratio, grab: grab, bounds: bounds)
    }
    var x0 = start.minX, x1 = start.maxX, y0 = start.minY, y1 = start.maxY
    if aboutCenter {
      // the opposite edge mirrors the one held, as far as both can go
      if grab.contains(.left) || grab.contains(.right) {
        let out = grab.contains(.left) ? -d.dx : d.dx
        let most = min(start.minX - bounds.minX, bounds.maxX - start.maxX)
        let e = max(min(out, most), (minW - start.width) / 2)
        x0 = start.minX - e; x1 = start.maxX + e
      }
      if grab.contains(.top) || grab.contains(.bottom) {
        let out = grab.contains(.top) ? -d.dy : d.dy
        let most = min(start.minY - bounds.minY, bounds.maxY - start.maxY)
        let e = max(min(out, most), (minH - start.height) / 2)
        y0 = start.minY - e; y1 = start.maxY + e
      }
      return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
    // crop.c:1830-1857
    if grab.contains(.left) { x0 = min(max(bounds.minX, start.minX + d.dx), x1 - minW) }
    if grab.contains(.top) { y0 = min(max(bounds.minY, start.minY + d.dy), y1 - minH) }
    if grab.contains(.right) { x1 = max(x0 + minW, min(bounds.maxX, start.maxX + d.dx)) }
    if grab.contains(.bottom) { y1 = max(y0 + minH, min(bounds.maxY, start.maxY + d.dy)) }
    let box = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    guard let ratio, ratio > 0 else { return box }
    return box.fitted(ratio: ratio, grab: grab, bounds: bounds)
  }

  /// the box scaled about its middle by what the pointer did to the held
  /// edges, its shape kept (crop.c:1782-1828, darktable's shift-drag)
  private static func scaledAboutCenter(_ grab: Grab, start: CGRect, by d: CGVector, bounds: CGRect,
                                        minSize: CGSize) -> CGRect {
    var ratio = 0.0
    if grab.contains(.left) || grab.contains(.right) {
      let xx = grab.contains(.left) ? d.dx : -d.dx
      ratio = (start.width - 2 * xx) / start.width
    }
    if grab.contains(.top) || grab.contains(.bottom) {
      let yy = grab.contains(.top) ? d.dy : -d.dy
      ratio = max(ratio, (start.height - 2 * yy) / start.height)
    }
    if start.width * ratio < minSize.width { ratio = minSize.width / start.width }
    if start.height * ratio < minSize.height { ratio = minSize.height / start.height }
    if start.width * ratio > bounds.width { ratio = bounds.width / start.width }
    if start.height * ratio > bounds.height { ratio = bounds.height / start.height }
    let w = start.width * ratio, h = start.height * ratio
    var x = start.minX - (w - start.width) / 2, y = start.minY - (h - start.height) / 2
    x = min(max(x, bounds.minX), bounds.maxX - w)
    y = min(max(y, bounds.minY), bounds.maxY - h)
    return CGRect(x: x, y: y, width: w, height: h)
  }

  /// the box moved by `d` (arrow keys), kept in `bounds`
  public static func nudged(_ box: CGRect, by d: CGVector, bounds: CGRect) -> CGRect {
    dragged(.move, start: box, by: d, bounds: bounds)
  }

  // MARK: constrained to the picture

  /// a box drag's result kept inside the picture `polygon` (convex, its
  /// corners in order), as Lightroom's crop does with Constrain to Image:
  /// after a rotation the picture's corners are empty, and the box is
  /// held out of them, not only inside the bounds. a moved box slides
  /// along the picture's edges; a freehand edge or corner stops at them;
  /// a box held to its shape (a ratio, or Option about its middle)
  /// shrinks toward the point that stays put. `box` as `dragged` gave it
  /// from `start`
  public static func constrained(_ box: CGRect, grab: Grab, start: CGRect, in polygon: [CGPoint],
                                 ratio: Double? = nil, aboutCenter: Bool = false) -> CGRect {
    // a box that starts past an edge, as the engine's rounding leaves one
    // that touched it, or one set before the picture turned, may go no
    // further past it
    let planes = halfPlanes(polygon).map { p in
      (n: p.n, c: max(p.c, corners(start).map { p.n.dx * $0.x + p.n.dy * $0.y }.max()!))
    }
    guard !planes.isEmpty, !inside(box, planes) else { return box }
    let w = box.width, h = box.height
    if grab == .move {
      // the box's top left within the picture shrunk by the box
      let room = planes.map { p in
        (p.n, p.c - [0.0, p.n.dx * w].max()! - [0.0, p.n.dy * h].max()!)
      }
      guard let o = project(box.origin, room) else { return start }
      return CGRect(origin: o, size: box.size)
    }
    let shaped = (ratio ?? 0) > 0 || aboutCenter
    if shaped {
      // the point that stays: the middle, the opposite corner, or the
      // middle of the opposite edge
      let ax = aboutCenter || !grab.contains(.left) && !grab.contains(.right) ? box.midX
        : grab.contains(.left) ? box.maxX : box.minX
      let ay = aboutCenter || !grab.contains(.top) && !grab.contains(.bottom) ? box.midY
        : grab.contains(.top) ? box.maxY : box.minY
      let a = CGPoint(x: ax, y: ay)
      guard planes.allSatisfy({ $0.n.dx * a.x + $0.n.dy * a.y <= $0.c + 1e-6 }) else { return start }
      var t = 1.0
      for p in planes {
        let along = p.n.dx * a.x + p.n.dy * a.y
        for c in corners(box) {
          let v = p.n.dx * (c.x - a.x) + p.n.dy * (c.y - a.y)
          if v > 1e-12 { t = min(t, (p.c - along) / v) }
        }
      }
      t = max(t, 0)
      return CGRect(x: a.x + (box.minX - a.x) * t, y: a.y + (box.minY - a.y) * t, width: w * t, height: h * t)
    }
    // freehand: the moving edges' x and y, held by every corner they
    // make, with each other and with the sides that stay
    let left = grab.contains(.left), top = grab.contains(.top)
    let horizontal = left || grab.contains(.right), vertical = top || grab.contains(.bottom)
    let fx = left ? box.maxX : box.minX, fy = top ? box.maxY : box.minY
    let q = CGPoint(x: left ? box.minX : box.maxX, y: top ? box.minY : box.maxY)
    let stayX = horizontal ? [fx] : [box.minX, box.maxX], stayY = vertical ? [fy] : [box.minY, box.maxY]
    var room: [(n: CGVector, c: Double)] = []
    for p in planes {
      if horizontal, vertical { room.append(p) }
      if horizontal, abs(p.n.dx) > 1e-12 {
        for y in stayY { room.append((CGVector(dx: p.n.dx, dy: 0), p.c - p.n.dy * y)) }
      }
      if vertical, abs(p.n.dy) > 1e-12 {
        for x in stayX { room.append((CGVector(dx: 0, dy: p.n.dy), p.c - p.n.dx * x)) }
      }
    }
    guard let r = project(q, room) else { return start }
    let x0 = horizontal ? min(fx, r.x) : box.minX, x1 = horizontal ? max(fx, r.x) : box.maxX
    let y0 = vertical ? min(fy, r.y) : box.minY, y1 = vertical ? max(fy, r.y) : box.maxY
    return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }

  /// the polygon's edges as half-planes n.p <= c, n pointing out
  static func halfPlanes(_ polygon: [CGPoint]) -> [(n: CGVector, c: Double)] {
    let k = polygon.count
    guard k >= 3 else { return [] }
    let o = CGPoint(x: polygon.map(\.x).reduce(0, +) / Double(k), y: polygon.map(\.y).reduce(0, +) / Double(k))
    return (0..<k).compactMap { i in
      let a = polygon[i], b = polygon[(i + 1) % k]
      var n = CGVector(dx: b.y - a.y, dy: -(b.x - a.x))
      let len = (n.dx * n.dx + n.dy * n.dy).squareRoot()
      guard len > 0 else { return nil }
      n = CGVector(dx: n.dx / len, dy: n.dy / len)
      if n.dx * (o.x - a.x) + n.dy * (o.y - a.y) > 0 { n = CGVector(dx: -n.dx, dy: -n.dy) }
      return (n, n.dx * a.x + n.dy * a.y)
    }
  }

  static func inside(_ r: CGRect, _ planes: [(n: CGVector, c: Double)], tolerance: Double = 1e-6) -> Bool {
    planes.allSatisfy { p in corners(r).allSatisfy { p.n.dx * $0.x + p.n.dy * $0.y <= p.c + tolerance } }
  }

  static func corners(_ r: CGRect) -> [CGPoint] {
    [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
     CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
  }

  /// the point nearest `p` that meets every n.p <= c: `p` itself, its
  /// foot on one of the lines, or where two of them cross. nil if none
  static func project(_ p: CGPoint, _ planes: [(n: CGVector, c: Double)]) -> CGPoint? {
    func ok(_ q: CGPoint) -> Bool { planes.allSatisfy { $0.n.dx * q.x + $0.n.dy * q.y <= $0.c + 1e-6 } }
    if ok(p) { return p }
    var best: CGPoint?, bestD = Double.infinity
    func consider(_ q: CGPoint) {
      guard ok(q) else { return }
      let d = (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)
      if d < bestD { (best, bestD) = (q, d) }
    }
    for a in planes {
      let nn = a.n.dx * a.n.dx + a.n.dy * a.n.dy
      let over = (a.n.dx * p.x + a.n.dy * p.y - a.c) / nn
      consider(CGPoint(x: p.x - a.n.dx * over, y: p.y - a.n.dy * over))
    }
    for i in planes.indices {
      for j in planes.indices where j > i {
        let a = planes[i], b = planes[j]
        let det = a.n.dx * b.n.dy - a.n.dy * b.n.dx
        guard abs(det) > 1e-12 else { continue }
        consider(CGPoint(x: (a.c * b.n.dy - a.n.dy * b.c) / det, y: (a.n.dx * b.c - a.c * b.n.dx) / det))
      }
    }
    return best
  }

  /// the size in whole pixels a box will crop to, as darktable shows it
  /// while the box is held (crop.c:1621-1647): floored, and for a ratio
  /// whose small aligners divide the size exactly, brought down to them,
  /// as _commit_box does. `d`, `n` are crop's ratio_d, ratio_n; 0 for none
  public static func pixelSize(_ box: CGRect, d: Int, n: Int) -> (width: Int, height: Int) {
    let width = Int(max(box.width, 0).rounded(.down)), height = Int(max(box.height, 0).rounded(.down))
    let (aw, ah) = aligners(width >= height ? d : n, width >= height ? n : d)
    guard aw <= 16, ah <= 16, aw > 1 || ah > 1 else { return (width, height) }
    return (width - width % aw, height - height % ah)
  }

  /// crop.c _reduce_aligners: the ratio's terms with their common small
  /// factors taken out
  static func aligners(_ w: Int, _ h: Int) -> (Int, Int) {
    var w = max(1, abs(w)), h = max(1, abs(h))
    for i in stride(from: 7, to: 1, by: -1) {
      while w % i == 0, h % i == 0 {
        w /= i
        h /= i
      }
    }
    return (w, h)
  }

  /// the size as the canvas shows it, width first
  public static func sizeText(_ size: (width: Int, height: Int)) -> String {
    "\(size.width) \u{00D7} \(size.height)"
  }

  /// where the rule-of-thirds lines cross the box
  public static func thirds(_ box: CGRect) -> (vertical: [Double], horizontal: [Double]) {
    ([box.minX + box.width / 3, box.minX + box.width * 2 / 3],
     [box.minY + box.height / 3, box.minY + box.height * 2 / 3])
  }
}

extension CGRect {
  /// crop.c _aspect_apply (779-887) in pixels: the box brought to `ratio`
  /// (width over height) by the sides `grab` did not move, or for a
  /// corner halfway between the pointer's box and the ratio's, then made
  /// smaller where it left `bounds`
  fileprivate func fitted(ratio aspect: Double, grab: CropBox.Grab, bounds: CGRect) -> CGRect {
    var x = minX, y = minY, w = width, h = height
    let targetH = w / aspect, targetW = h * aspect
    switch grab {
    case [.left, .top]:
      x = x + w - (targetW + w) / 2
      y = y + h - (targetH + h) / 2
      w = (targetW + w) / 2
      h = (targetH + h) / 2
    case [.right, .top]:
      y = y + h - (targetH + h) / 2
      w = (targetW + w) / 2
      h = (targetH + h) / 2
    case [.right, .bottom]:
      w = (targetW + w) / 2
      h = (targetH + h) / 2
    case [.left, .bottom]:
      h = (targetH + h) / 2
      x = x + w - (targetW + w) / 2
      w = (targetW + w) / 2
    default:
      if !grab.isDisjoint(with: [.left, .right]) {
        let off = targetH - h
        h += off
        y -= off / 2
      } else if !grab.isDisjoint(with: [.top, .bottom]) {
        let off = targetW - w
        w += off
        x -= off / 2
      }
    }
    // now fix outside boxes
    if x < bounds.minX {
      let prevH = h
      h *= (w + x - bounds.minX) / w
      w = w + x - bounds.minX
      x = bounds.minX
      if grab.contains(.top) { y += prevH - h }
    }
    if y < bounds.minY {
      let prevW = w
      w *= (h + y - bounds.minY) / h
      h = h + y - bounds.minY
      y = bounds.minY
      if grab.contains(.left) { x += prevW - w }
    }
    if x + w > bounds.maxX {
      let prevH = h
      h *= (bounds.maxX - x) / w
      w = bounds.maxX - x
      if grab.contains(.top) { y += prevH - h }
    }
    if y + h > bounds.maxY {
      let prevW = w
      w *= (bounds.maxY - y) / h
      h = bounds.maxY - y
      if grab.contains(.left) { x += prevW - w }
    }
    x = min(max(x, bounds.minX), bounds.maxX)
    y = min(max(y, bounds.minY), bounds.maxY)
    return CGRect(x: x, y: y, width: min(max(w, 0), bounds.maxX - x), height: min(max(h, 0), bounds.maxY - y))
  }
}
