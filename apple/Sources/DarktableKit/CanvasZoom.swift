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

  public init(x: Int, y: Int, width: Int, height: Int, scale: Double, imageWidth: Int, imageHeight: Int) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
    self.scale = scale
    self.imageWidth = imageWidth
    self.imageHeight = imageHeight
  }

  /// the part of the image it shows, in image pixels
  public var imageRect: CGRect {
    guard scale > 0 else { return .zero }
    return CGRect(x: Double(x) / scale, y: Double(y) / scale,
                  width: Double(width) / scale, height: Double(height) / scale)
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
/// `maximum`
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
    return min(canvas.width / image.width, canvas.height / image.height)
  }

  public var maxScale: Double { max(Self.maximum, fitScale) }

  private static let epsilon = 1e-6
  public var isActualSize: Bool { abs(scale - 1) < Self.epsilon }
  public var canZoomIn: Bool { scale < maxScale - Self.epsilon }
  public var canZoomOut: Bool { !fitting }

  public var request: ZoomRequest {
    guard !fitting, image.width > 0, image.height > 0 else { return .fit }
    return .region(scale: scale, x: center.x / image.width, y: center.y / image.height)
  }

  // MARK: changing the view

  public mutating func fit() {
    scale = fitScale
    center = CGPoint(x: image.width / 2, y: image.height / 2)
    fitting = true
  }

  /// zoom to `newScale`, keeping the image point under `point` there
  public mutating func zoom(to newScale: Double, about point: CGPoint) {
    let anchor = imagePoint(point)
    let s = min(max(newScale, fitScale), maxScale)
    if s <= fitScale + Self.epsilon {
      fit()
      return
    }
    scale = s
    fitting = false
    center = CGPoint(x: anchor.x - (point.x - canvas.width / 2) / s,
                     y: anchor.y - (point.y - canvas.height / 2) / s)
    clamp()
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

  // keep the canvas on the image where the image is larger, and the
  // image centered where it is smaller
  private mutating func clamp() {
    func axis(_ c: Double, _ length: Double, _ view: Double) -> Double {
      let half = view / 2 / scale
      return length * scale <= view ? length / 2 : min(max(c, half), length - half)
    }
    center = CGPoint(x: axis(center.x, image.width, canvas.width), y: axis(center.y, image.height, canvas.height))
  }

  // MARK: mapping

  private var canvasCenter: CGPoint { CGPoint(x: canvas.width / 2, y: canvas.height / 2) }

  /// where the image's top-left corner lies on the canvas, in whole
  /// pixels: a frame rendered at the canvas's scale then lands on device
  /// pixels exactly, rather than being resampled half a pixel off
  public var origin: CGPoint {
    CGPoint(x: (canvas.width / 2 - center.x * scale).rounded(),
            y: (canvas.height / 2 - center.y * scale).rounded())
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

  /// the part of the image on the canvas, in image pixels
  public var visibleImageRect: CGRect {
    let a = imagePoint(.zero), b = imagePoint(CGPoint(x: canvas.width, y: canvas.height))
    return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
      .intersection(CGRect(origin: .zero, size: image))
  }
}
