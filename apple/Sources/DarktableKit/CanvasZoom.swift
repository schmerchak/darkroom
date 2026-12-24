import CoreGraphics

/// what a canvas asks the engine to render: the whole image fitted, or
/// the part around an image point at a scale
public enum ZoomRequest: Equatable, Sendable {
  case fit
  /// scale in canvas pixels per image pixel; x, y the image point at the
  /// canvas's center, as fractions of the image's width and height
  case region(scale: Double, x: Double, y: Double)
}

/// where a rendered frame lies in the image: its top-left pixel in the
/// image scaled by `scale`, its size in those pixels, and the image's
/// size. the image is the pipe's output: cropped, at full resolution
public struct FrameRegion: Equatable, Sendable {
  public var x, y, width, height: Int
  public var scale: Double
  public var imageWidth, imageHeight: Int
  /// where its top-left corner lies in the image, in image pixels: not
  /// x / scale, y / scale, which is off by up to a few pixels of the
  /// frame (dte_frame_origin)
  public var left, top: Double

  public init(x: Int, y: Int, width: Int, height: Int, scale: Double, imageWidth: Int, imageHeight: Int,
              left: Double? = nil, top: Double? = nil) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.scale = scale
    self.imageWidth = imageWidth
    self.imageHeight = imageHeight
    self.left = left ?? (scale > 0 ? Double(x) / scale : 0)
    self.top = top ?? (scale > 0 ? Double(y) / scale : 0)
  }

  /// a whole photo's preview of `width` x `height` pixels. `full`: the photo's
  /// size as the library knows it, turned or not. it is taken as it is where
  /// it can have been rounded to the preview's: worked out from a preview of
  /// 1024 pixels, a side is off by up to 7, and the photo moves as its render
  /// comes. a preview of another shape, cropped, has only its longer side
  public init(preview width: Int, _ height: Int, full: CGSize?) {
    var size = CGSize(width: width, height: height), scale = 1.0
    if let full, full.width > 0, full.height > 0 {
      let turned = CGSize(width: full.height, height: full.width)
      func off(_ s: CGSize) -> Double {
        let k = max(size.width, size.height) / max(s.width, s.height)
        return max(abs(s.width * k - size.width), abs(s.height * k - size.height))
      }
      let known = off(turned) < off(full) ? turned : full
      scale = max(size.width, size.height) / max(full.width, full.height)
      size = off(known) <= 1 ? known : CGSize(width: (size.width / scale).rounded(), height: (size.height / scale).rounded())
    }
    self.init(x: 0, y: 0, width: width, height: height, scale: scale, imageWidth: Int(size.width), imageHeight: Int(size.height))
  }

  /// the part of the image it shows, in image pixels: each of its pixels
  /// a square 1 / scale wide
  public var imageRect: CGRect {
    guard scale > 0 else { return .zero }
    return CGRect(x: left, y: top, width: Double(width) / scale, height: Double(height) / scale)
  }

  public var imageSize: CGSize { CGSize(width: imageWidth, height: imageHeight) }
  /// it shows the whole image: the pipe rounds the scaled size down
  public var isWhole: Bool {
    x == 0 && y == 0 && Double(width) >= Double(imageWidth) * scale - 1
      && Double(height) >= Double(imageHeight) * scale - 1
  }
}

/// how a canvas shows an image: its scale and the image point at the
/// canvas's center. canvas points are in device pixels, origin at the top
/// left, as are image points; so at scale 1, "actual size", one image
/// pixel is one device pixel, as Photoshop, Lightroom and Capture One show
/// 100% on a Retina display, and not one point, which would show four
/// device pixels per image pixel and hide the sharpness being judged.
/// the image never zooms out past fitting the canvas, nor in past
/// `maximum`. zoomed in, it pans up to half the canvas past its edges, so
/// any corner can be brought to the canvas's center; fitted, it stays
/// centered
public struct CanvasZoom: Equatable, Sendable {
  public static let maximum = 4.0
  /// what Zoom In and Zoom Out step through, between fit and maximum
  public static let stops: [Double] = [1 / 8, 1 / 6, 1 / 4, 1 / 3, 1 / 2, 2 / 3, 1, 2, 3, 4]

  public private(set) var canvas: CGSize
  public private(set) var image: CGSize
  public private(set) var scale: Double
  /// the image point at the canvas's center
  public private(set) var center: CGPoint
  /// the whole image is shown, and stays so when the canvas resizes
  public private(set) var fitting: Bool
  /// room kept clear around the image at fit, in canvas pixels: crop mode
  /// shrinks the image, as Lightroom's crop tool does, so the box's
  /// handles fit around it and its prompt covers none of it
  public private(set) var insets = Insets.zero

  /// room on each side of the canvas, in canvas pixels
  public struct Insets: Equatable, Sendable {
    public var top, left, bottom, right: Double
    public init(top: Double, left: Double, bottom: Double, right: Double) {
      (self.top, self.left, self.bottom, self.right) = (top, left, bottom, right)
    }
    public static let zero = Insets(top: 0, left: 0, bottom: 0, right: 0)
  }

  public init(canvas: CGSize, image: CGSize) {
    self.canvas = canvas
    self.image = image
    scale = 1
    center = .zero
    fitting = true
    fit()
  }

  public var fitScale: Double {
    guard image.width > 0, image.height > 0, canvas.width > 0, canvas.height > 0 else { return 1 }
    let w = canvas.width - insets.left - insets.right, h = canvas.height - insets.top - insets.bottom
    // insets that leave no room are ignored
    guard w > 0, h > 0 else { return min(canvas.width / image.width, canvas.height / image.height) }
    return min(w / image.width, h / image.height)
  }

  public var maxScale: Double { max(Self.maximum, fitScale) }

  private static let epsilon = 1e-6
  public var isActualSize: Bool { abs(scale - 1) < Self.epsilon }
  public var canZoomIn: Bool { scale < maxScale - Self.epsilon }
  public var canZoomOut: Bool { !fitting }

  /// the center is kept where the canvas covers only the image, as the
  /// engine would clamp it: past an edge the canvas's worth at the edge is
  /// rendered, and moving within the margin asks for nothing new
  public var request: ZoomRequest {
    guard !fitting, image.width > 0, image.height > 0 else { return .fit }
    let c = onImage
    return .region(scale: scale, x: c.x / image.width, y: c.y / image.height)
  }

  // MARK: changing the view

  public mutating func fit() {
    scale = fitScale
    // the image's middle at the middle of the room the insets leave
    let fits = canvas.width - insets.left - insets.right > 0 && canvas.height - insets.top - insets.bottom > 0
    let dx = fits ? (insets.left - insets.right) / 2 : 0, dy = fits ? (insets.top - insets.bottom) / 2 : 0
    center = CGPoint(x: image.width / 2 - dx / scale, y: image.height / 2 - dy / scale)
    fitting = true
  }

  /// zoom to `newScale`, keeping the image point under `point` there.
  /// a zoom shows no more of the margin than was shown, and zooming out
  /// takes it away in step, so that none is left at fit
  public mutating func zoom(to newScale: Double, about point: CGPoint) {
    let anchor = imagePoint(point)
    let s = min(max(newScale, fitScale), maxScale)
    if s <= fitScale + Self.epsilon {
      fit()
      return
    }
    // fitted with insets, the image is off the canvas's middle by as
    // much: kept as a margin, so zooming in from fit does not jump
    var margin = marginShown
    if s < scale {
      let left = (s - fitScale) / (scale - fitScale)
      margin = CGVector(dx: margin.dx * left, dy: margin.dy * left)
    }
    scale = s
    fitting = false
    center = CGPoint(x: anchor.x - (point.x - canvas.width / 2) / s,
                     y: anchor.y - (point.y - canvas.height / 2) / s)
    clamp(margin: margin)
  }

  /// how much further a pinch zooms than the trackpad's magnification:
  /// at 1, the scale tracked the magnification and felt weak
  public static let pinchGain = 1.75

  /// the zoom factor for a pinch event's magnification. a power, so that
  /// pinching back by as much returns to the same scale
  public static func pinchFactor(_ magnification: Double) -> Double {
    pow(max(1 + magnification, 1e-3), pinchGain)
  }

  /// zoom by a factor, as a pinch does
  public mutating func zoom(by factor: Double, about point: CGPoint) {
    guard factor > 0 else { return }
    zoom(to: scale * factor, about: point)
  }

  /// move the image by `delta` canvas pixels, as content follows the
  /// fingers on a trackpad
  public mutating func pan(by delta: CGVector) {
    guard !fitting else { return }
    center.x -= delta.dx / scale
    center.y -= delta.dy / scale
    clamp()
  }

  /// punch in to actual size at the pointer, or back out to fit: what a
  /// double-click and a smart zoom do. at or past actual size it fits
  public mutating func punch(at point: CGPoint) {
    if fitting || scale < 1 - Self.epsilon {
      zoom(to: 1, about: point)
    } else {
      fit()
    }
  }

  public mutating func actualSize() { zoom(to: 1, about: canvasCenter) }

  /// the next stop up, about the canvas's center
  public mutating func zoomIn() {
    let next = Self.stops.first { $0 > scale * (1 + 1e-3) } ?? maxScale
    zoom(to: max(next, fitScale), about: canvasCenter)
  }

  /// the next stop down, or fit
  public mutating func zoomOut() {
    guard let next = Self.stops.last(where: { $0 < scale / (1 + 1e-3) }), next > fitScale else {
      fit()
      return
    }
    zoom(to: next, about: canvasCenter)
  }

  /// one of the stops, about the canvas's center; one that is not above
  /// fit fits the image
  public mutating func zoom(toStop stop: Double) {
    if stop > fitScale { zoom(to: stop, about: canvasCenter) } else { fit() }
  }

  /// the canvas changed size: a fitted image fits again, a zoomed one
  /// keeps its scale and center as far as the new size allows
  public mutating func resize(canvas size: CGSize) {
    canvas = size
    if fitting || scale <= fitScale { fit() } else { clamp() }
  }

  /// the image changed size, as when a crop changes. a zoomed view keeps
  /// its center at the same fraction of the image
  public mutating func resize(image size: CGSize) {
    guard size != image else { return }
    let fraction = image.width > 0 && image.height > 0
      ? CGPoint(x: center.x / image.width, y: center.y / image.height) : CGPoint(x: 0.5, y: 0.5)
    image = size
    if fitting || scale <= fitScale {
      fit()
    } else {
      center = CGPoint(x: fraction.x * size.width, y: fraction.y * size.height)
      clamp()
    }
  }

  /// the image was turned or mirrored by `turn`: a fitted view fits the
  /// turned image, a zoomed one keeps its scale and shows the same part of
  /// the picture, turned, as Preview does
  public mutating func turn(by turn: Orientation) {
    guard turn != .none else { return }
    let fraction = image.width > 0 && image.height > 0
      ? turn.map(CGPoint(x: center.x / image.width, y: center.y / image.height)) : CGPoint(x: 0.5, y: 0.5)
    if turn.swapsAxes { image = CGSize(width: image.height, height: image.width) }
    if fitting || scale <= fitScale {
      fit()
    } else {
      center = CGPoint(x: fraction.x * image.width, y: fraction.y * image.height)
      clamp()
    }
  }

  /// the image became `size` by a crop shown or taken away: the part of
  /// it at `shift` in the new image is what was at the old one's origin.
  /// a fitted view fits the new image within `insets`; a zoomed one keeps
  /// its scale on the same part of the picture
  public mutating func recrop(image size: CGSize, shift: CGVector, insets: Insets) {
    self.insets = insets
    image = size
    if fitting || scale <= fitScale {
      fit()
    } else {
      center = CGPoint(x: center.x + shift.dx, y: center.y + shift.dy)
      clamp()
    }
  }

  /// the room kept at fit changed: a fitted view fits again
  public mutating func setInsets(_ insets: Insets) {
    guard insets != self.insets else { return }
    self.insets = insets
    if fitting || scale <= fitScale { fit() }
  }

  /// the view drawn at another scale and origin, as an animation's frame
  /// is: what it asks of the engine stays this one's
  public func showing(scale s: Double, origin o: CGPoint) -> CanvasZoom {
    guard s > 0 else { return self }
    var z = self
    z.scale = s
    z.center = CGPoint(x: (canvas.width / 2 - o.x) / s, y: (canvas.height / 2 - o.y) / s)
    return z
  }

  /// a frame of an animation from `from`, the same image drawn elsewhere,
  /// to this view: the image's place on the canvas moved a fraction `t`
  /// of the way, its corners along straight lines
  public func moving(from: CanvasZoom, _ t: Double) -> CanvasZoom {
    let t = min(max(t, 0), 1)
    let a = from.origin, b = origin
    return showing(scale: from.scale + (scale - from.scale) * t,
                   origin: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
  }

  /// how fast a drag held at the canvas's edge scrolls the view, as a
  /// pan's delta per second in canvas pixels: from `zone` inside an edge
  /// and past it, faster the deeper, as Lightroom and Photoshop scroll
  /// under a held handle. none at fit, and none toward a side whose image
  /// edge is already `zone` or more inside the canvas: there is nothing
  /// more to show. `point` is a point in canvas pixels
  public func autoscroll(at p: CGPoint, point: Double, zone: Double = 12) -> CGVector {
    guard !fitting, point > 0 else { return .zero }
    let z = zone * point
    let topLeft = canvasPoint(.zero), bottomRight = canvasPoint(CGPoint(x: image.width, y: image.height))
    // points a second for a pointer `depth` points into the zone or past it
    func speed(_ depth: Double) -> Double { min(60 + 15 * depth / point, 1500) * point }
    func axis(_ v: Double, _ length: Double, _ lo: Double, _ hi: Double) -> Double {
      if v < z, lo < z { return speed(z - v) }
      if v > length - z, hi > length - z { return -speed(v - (length - z)) }
      return 0
    }
    return CGVector(dx: axis(p.x, canvas.width, topLeft.x, bottomRight.x),
                    dy: axis(p.y, canvas.height, topLeft.y, bottomRight.y))
  }

  // the center that keeps the canvas on the image where the image is
  // larger, and the image centered where it is smaller
  private func onImage(_ c: Double, _ length: Double, _ view: Double) -> Double {
    let half = view / 2 / scale
    return length * scale <= view ? length / 2 : min(max(c, half), length - half)
  }

  private var onImage: CGPoint {
    CGPoint(x: onImage(center.x, image.width, canvas.width), y: onImage(center.y, image.height, canvas.height))
  }

  // how far the view is panned past the image, in canvas pixels: negative
  // past the left or top edge
  private var marginShown: CGVector {
    let c = onImage
    return CGVector(dx: (center.x - c.x) * scale, dy: (center.y - c.y) * scale)
  }

  // keep the center on the image, so a corner comes no further than the
  // canvas's center; with `margin`, also within that many canvas pixels
  // past the image on its side
  private mutating func clamp(margin: CGVector? = nil) {
    func axis(_ c: Double, _ length: Double, _ view: Double, _ margin: CGFloat?) -> Double {
      var lo = 0.0, hi = length
      if let margin {
        let on = onImage(c, length, view)
        lo = max(lo, on + min(margin, 0) / scale)
        hi = min(hi, on + max(margin, 0) / scale)
      }
      return min(max(c, lo), hi)
    }
    center = CGPoint(x: axis(center.x, image.width, canvas.width, margin?.dx),
                     y: axis(center.y, image.height, canvas.height, margin?.dy))
  }

  // MARK: mapping

  private var canvasCenter: CGPoint { CGPoint(x: canvas.width / 2, y: canvas.height / 2) }

  /// where the image's top-left corner lies on the canvas. not rounded to
  /// whole pixels: a slow pan or pinch would move the image in 1 px
  /// steps. off the pixel grid the canvas resamples with Catmull-Rom
  /// (the shader in Clipping.swift)
  public var origin: CGPoint {
    CGPoint(x: canvas.width / 2 - center.x * scale,
            y: canvas.height / 2 - center.y * scale)
  }

  public func canvasPoint(_ p: CGPoint) -> CGPoint {
    let o = origin
    return CGPoint(x: o.x + p.x * scale, y: o.y + p.y * scale)
  }

  public func imagePoint(_ p: CGPoint) -> CGPoint {
    let o = origin
    return CGPoint(x: (p.x - o.x) / scale, y: (p.y - o.y) / scale)
  }

  public func canvasRect(_ r: CGRect) -> CGRect {
    let o = canvasPoint(r.origin)
    return CGRect(x: o.x, y: o.y, width: r.width * scale, height: r.height * scale)
  }

  /// the part of the image between two canvas points, as a rectangle
  /// dragged from one to the other: clipped to the image, as the canvas
  /// shows a margin past its edges. empty where it misses the image
  public func imageRect(from a: CGPoint, to b: CGPoint) -> CGRect {
    let p = imagePoint(a), q = imagePoint(b)
    let r = CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
    let clipped = r.intersection(CGRect(origin: .zero, size: image))
    return clipped.isNull ? .zero : clipped
  }

  /// the part of the image on the canvas, in image pixels
  public var visibleImageRect: CGRect {
    let a = imagePoint(.zero), b = imagePoint(CGPoint(x: canvas.width, y: canvas.height))
    return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
      .intersection(CGRect(origin: .zero, size: image))
  }
}

/// what the zoom controls and commands show and can do now. it changes only
/// when one of them does, never per gesture event
public struct ZoomState: Equatable, Sendable {
  public private(set) var canZoomIn = false
  public private(set) var canZoomOut = false
  public private(set) var isActualSize = false
  public private(set) var hasImage = false
  /// the stop the image is at; nil at fit and between two
  public private(set) var stop: Double?
  /// the first of the stops that shows it larger than fit
  private var firstStop = 0

  /// no image
  public init() {}

  public init(_ zoom: CanvasZoom) {
    canZoomIn = zoom.canZoomIn
    canZoomOut = zoom.canZoomOut
    isActualSize = zoom.isActualSize
    hasImage = true
    stop = zoom.fitting ? nil : CanvasZoom.stops.first { abs($0 - zoom.scale) < 1e-3 * $0 }
    firstStop = CanvasZoom.stops.firstIndex { $0 > zoom.fitScale } ?? CanvasZoom.stops.count
  }

  public var isFit: Bool { hasImage && !canZoomOut }
  /// smaller than fit, the image would not fill the canvas
  public func allows(stop: Double) -> Bool {
    hasImage && CanvasZoom.stops.dropFirst(firstStop).contains(stop)
  }

  /// "100%", and "33%" for a third
  public static func title(stop: Double) -> String { "\(Int((stop * 100).rounded()))%" }
}
