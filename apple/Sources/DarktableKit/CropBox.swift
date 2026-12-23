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
