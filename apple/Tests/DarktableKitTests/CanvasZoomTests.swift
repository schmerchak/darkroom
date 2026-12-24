import CoreGraphics
import Metal
import Testing
@testable import DarktableKit

private let canvas = CGSize(width: 1800, height: 1200)
// a 6000x4000 raw, as the Sony sample
private let image = CGSize(width: 6000, height: 4000)

private func close(_ a: CGPoint, _ b: CGPoint, _ tolerance: Double = 1) -> Bool {
  abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
}

struct CanvasZoomTests {
  @Test func startsFittedAndCentered() {
    let z = CanvasZoom(canvas: canvas, image: image)
    #expect(z.fitting)
    #expect(z.scale == 0.3)
    #expect(z.request == .fit)
    #expect(z.canvasRect(CGRect(origin: .zero, size: image)) == CGRect(x: 0, y: 0, width: 1800, height: 1200))
    #expect(!z.canZoomOut)
    #expect(z.canZoomIn)
  }

  @Test func fitCentersTheShortSide() {
    let z = CanvasZoom(canvas: CGSize(width: 2000, height: 1200), image: image)
    #expect(z.scale == 0.3)
    // 1800 wide, centered in 2000
    #expect(z.canvasPoint(.zero) == CGPoint(x: 100, y: 0))
  }

  @Test func zoomKeepsThePointUnderThePointer() {
    var z = CanvasZoom(canvas: canvas, image: image)
    let pointer = CGPoint(x: 400, y: 300)
    let under = z.imagePoint(pointer)
    z.zoom(by: 2.5, about: pointer)
    #expect(!z.fitting)
    #expect(abs(z.scale - 0.75) < 1e-9)
    #expect(close(z.imagePoint(pointer), under, 2))
  }

  @Test func zoomIsClampedBetweenFitAndMaximum() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoom(by: 100, about: CGPoint(x: 900, y: 600))
    #expect(z.scale == CanvasZoom.maximum)
    #expect(!z.canZoomIn)
    z.zoom(by: 0.001, about: CGPoint(x: 900, y: 600))
    #expect(z.fitting)
    #expect(z.scale == 0.3)
  }

  @Test func zoomingOutToFitFitsAgainOnResize() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoom(by: 2, about: .zero)
    z.zoom(by: 0.4, about: .zero)
    #expect(z.fitting)
    z.resize(canvas: CGSize(width: 900, height: 600))
    #expect(z.scale == 0.15)
  }

  @Test func panReachesHalfTheCanvasPastTheEdges() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.actualSize()
    #expect(z.center == CGPoint(x: 3000, y: 2000))
    z.pan(by: CGVector(dx: 100, dy: -50))
    // content follows the fingers: the image moves right, so the view
    // looks further left
    #expect(z.center == CGPoint(x: 2900, y: 2050))
    // the top-left corner as far as the canvas's center, and no further
    z.pan(by: CGVector(dx: 1e6, dy: 1e6))
    #expect(z.center == .zero)
    #expect(z.canvasPoint(.zero) == CGPoint(x: 900, y: 600))
    z.pan(by: CGVector(dx: -1e6, dy: -1e6))
    #expect(z.canvasPoint(CGPoint(x: 6000, y: 4000)) == CGPoint(x: 900, y: 600))
  }

  @Test func theRequestStaysOnTheImage() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.actualSize()
    z.pan(by: CGVector(dx: 1e6, dy: 1e6))
    // the engine is asked for the canvas's worth at the corner, not for
    // pixels outside the image
    #expect(z.request == .region(scale: 1, x: 900.0 / 6000, y: 600.0 / 4000))
    #expect(z.visibleImageRect == CGRect(x: 0, y: 0, width: 900, height: 600))
    // moving within the margin asks for nothing new
    let before = z.request
    z.pan(by: CGVector(dx: -300, dy: -200))
    #expect(z.request == before)
  }

  @Test func panDoesNothingAtFit() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.pan(by: CGVector(dx: 300, dy: 300))
    #expect(z.center == CGPoint(x: 3000, y: 2000))
    #expect(z.fitting)
  }

  @Test func anImageSmallerThanTheCanvasStartsCenteredOnThatAxis() {
    // a panorama: zoomed until it fills the width, its height still fits
    var z = CanvasZoom(canvas: canvas, image: CGSize(width: 12000, height: 2000))
    z.zoom(to: 0.5, about: CGPoint(x: 900, y: 600))
    #expect(z.center.y == 1000)
    #expect(z.canvasPoint(.zero).y == 100)
    #expect(z.request == .region(scale: 0.5, x: 0.5, y: 0.5))
    // its corners still reach the canvas's center
    z.pan(by: CGVector(dx: 0, dy: 1e6))
    #expect(z.canvasPoint(.zero).y == 600)
    #expect(z.request == .region(scale: 0.5, x: 0.5, y: 0.5))
  }

  @Test func punchInGoesToActualSizeAtThePointerAndBack() {
    var z = CanvasZoom(canvas: canvas, image: image)
    let pointer = CGPoint(x: 450, y: 300)
    let under = z.imagePoint(pointer)
    #expect(close(under, CGPoint(x: 1500, y: 1000)))
    z.punch(at: pointer)
    #expect(z.isActualSize)
    #expect(close(z.imagePoint(pointer), under))
    z.punch(at: pointer)
    #expect(z.fitting)
  }

  @Test func punchInNearAnEdgeKeepsTheCanvasOnTheImage() {
    // in the margin left of the fitted image, which starts at x 100
    var z = CanvasZoom(canvas: CGSize(width: 2000, height: 1200), image: image)
    z.punch(at: CGPoint(x: 50, y: 0))
    #expect(z.isActualSize)
    #expect(z.canvasPoint(.zero) == .zero)
  }

  @Test func punchInWhilePastAnEdgeKeepsThePointUnderThePointer() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoom(to: 0.5, about: CGPoint(x: 900, y: 600))
    z.pan(by: CGVector(dx: 1e6, dy: 1e6))
    #expect(z.canvasPoint(.zero) == CGPoint(x: 900, y: 600))
    let pointer = CGPoint(x: 1000, y: 700)
    let under = z.imagePoint(pointer)
    #expect(close(under, CGPoint(x: 200, y: 200)))
    z.punch(at: pointer)
    #expect(z.isActualSize)
    #expect(close(z.imagePoint(pointer), under))
  }

  @Test func zoomingInAboutACornerAtTheCenterKeepsItThere() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.actualSize()
    z.pan(by: CGVector(dx: 1e6, dy: 1e6))
    z.zoom(by: 2, about: CGPoint(x: 900, y: 600))
    #expect(z.scale == 2)
    #expect(z.canvasPoint(.zero) == CGPoint(x: 900, y: 600))
  }

  @Test func zoomingOutAddsNoMargin() {
    var z = CanvasZoom(canvas: canvas, image: image)
    // the top-left corner at the canvas's top left
    z.zoom(to: 1, about: .zero)
    #expect(z.canvasPoint(.zero) == .zero)
    // about the bottom right, the corner would come to the center
    z.zoom(by: 0.5, about: CGPoint(x: 1800, y: 1200))
    #expect(z.scale == 0.5)
    #expect(z.canvasPoint(.zero) == .zero)
  }

  @Test func zoomingOutTakesTheMarginAwayByFit() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.actualSize()
    z.pan(by: CGVector(dx: 1e6, dy: 1e6))
    // halfway from 100% to fit (0.3): half the margin is left
    z.zoom(to: 0.65, about: CGPoint(x: 900, y: 600))
    #expect(close(z.canvasPoint(.zero), CGPoint(x: 450, y: 300)))
    z.zoom(to: 0.3, about: CGPoint(x: 900, y: 600))
    #expect(z.fitting)
    #expect(z.canvasPoint(.zero) == .zero)
  }

  @Test func aCanvasResizeKeepsTheMargin() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.actualSize()
    z.pan(by: CGVector(dx: 1e6, dy: 1e6))
    z.resize(canvas: CGSize(width: 1000, height: 800))
    #expect(z.center == .zero)
    #expect(z.canvasPoint(.zero) == CGPoint(x: 500, y: 400))
  }

  // the inspector sliding away and back resizes the canvas a step at a
  // time: a zoomed image keeps the point at the canvas's center there,
  // and is back where it was at the end
  @Test func anInspectorSlidingAwayAndBackKeepsTheCenter() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoom(to: 0.5, about: CGPoint(x: 600, y: 500))
    let center = z.center
    let widths = stride(from: 1800.0, through: 2440, by: 16).map { $0 }
    for w in widths + widths.reversed() {
      z.resize(canvas: CGSize(width: w, height: 1200))
      #expect(z.center == center)
      #expect(z.scale == 0.5)
    }
  }

  // fitted, it fits again at every step of the slide
  @Test func aFittedImageRefitsAsTheInspectorSlides() {
    var z = CanvasZoom(canvas: canvas, image: image)
    for w in stride(from: 1800.0, through: 2440, by: 16) {
      z.resize(canvas: CGSize(width: w, height: 1200))
      #expect(z.fitting)
      #expect(z.scale == min(w / 6000, 1200 / 4000))
      #expect(z.center == CGPoint(x: 3000, y: 2000))
    }
  }

  @Test func aPinchZoomsMoreThanItsMagnification() {
    #expect(CanvasZoom.pinchGain >= 1.5 && CanvasZoom.pinchGain <= 2)
    let m = 0.1
    #expect(abs(CanvasZoom.pinchFactor(m) - pow(1 + m, CanvasZoom.pinchGain)) < 1e-12)
    // pinching back by as much returns to where it started
    let back = 1 / (1 + m) - 1
    #expect(abs(CanvasZoom.pinchFactor(m) * CanvasZoom.pinchFactor(back) - 1) < 1e-12)
    #expect(CanvasZoom.pinchFactor(-1) > 0)
  }

  @Test func punchFromPastActualSizeFits() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoom(to: 3, about: .zero)
    z.punch(at: .zero)
    #expect(z.fitting)
  }

  @Test func aSubPixelPanMovesTheImageByExactlyThatMuch() {
    var z = CanvasZoom(canvas: CGSize(width: 1801, height: 1199), image: image)
    z.actualSize()
    let point = CGPoint(x: 1234, y: 987)
    let before = z.canvasPoint(point)
    z.pan(by: CGVector(dx: 0.37, dy: 0.61))
    let after = z.canvasPoint(point)
    #expect(abs(after.x - before.x - 0.37) < 1e-9)
    #expect(abs(after.y - before.y - 0.61) < 1e-9)
    // and back: the canvas maps to the image and back without rounding
    #expect(close(z.imagePoint(after), point, 1e-9))
  }

  @Test func aSlowPanSweepMovesTheImageWithoutSteps() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoom(to: 0.6, about: CGPoint(x: 900, y: 600))
    let corner = z.canvasPoint(.zero)
    for i in 1...40 {
      z.pan(by: CGVector(dx: 0.1, dy: -0.1))
      let p = z.canvasPoint(.zero)
      #expect(abs(p.x - corner.x - 0.1 * Double(i)) < 1e-9)
      #expect(abs(p.y - corner.y + 0.1 * Double(i)) < 1e-9)
    }
  }

  @Test func aPinchKeepsThePointUnderThePointerExactly() {
    var z = CanvasZoom(canvas: canvas, image: image)
    let pointer = CGPoint(x: 517.3, y: 811.9)
    let under = z.imagePoint(pointer)
    for _ in 0..<12 {
      z.zoom(by: 1.07, about: pointer)
      #expect(close(z.canvasPoint(under), pointer, 1e-6))
    }
  }

  @Test func zoomInAndOutStepThroughStops() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoomIn()
    #expect(z.scale == 1.0 / 3)
    z.zoomIn()
    z.zoomIn()
    z.zoomIn()
    #expect(z.isActualSize)
    z.zoomIn()
    z.zoomIn()
    z.zoomIn()
    #expect(z.scale == 4)
    z.zoomIn()
    #expect(z.scale == 4)
    z.zoomOut()
    #expect(z.scale == 3)
    for _ in 0..<5 { z.zoomOut() }
    #expect(z.scale == 1.0 / 3)
    z.zoomOut()
    #expect(z.fitting)
  }

  @Test func requestNamesTheCenterAsFractions() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoom(to: 1, about: CGPoint(x: 1800, y: 1200))
    // the bottom-right corner was under the pointer; clamped so the
    // canvas stays on the image
    #expect(z.request == .region(scale: 1, x: 5100.0 / 6000, y: 3400.0 / 4000))
  }

  @Test func visibleRectIsTheCanvasInImagePixels() {
    var z = CanvasZoom(canvas: canvas, image: image)
    #expect(z.visibleImageRect == CGRect(origin: .zero, size: image))
    z.actualSize()
    #expect(z.visibleImageRect == CGRect(x: 2100, y: 1400, width: 1800, height: 1200))
    z.zoom(to: 2, about: CGPoint(x: 900, y: 600))
    #expect(z.visibleImageRect == CGRect(x: 2550, y: 1700, width: 900, height: 600))
  }

  @Test func aCropKeepsTheCenterAtItsFraction() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoom(to: 1, about: CGPoint(x: 600, y: 400))
    let before = z.request
    z.resize(image: CGSize(width: 5000, height: 4000))
    guard case .region(_, let x0, _) = before, case .region(_, let x1, _) = z.request else {
      Issue.record("not zoomed")
      return
    }
    #expect(abs(x0 - x1) < 1e-9)
  }

  @Test func frameRegionInImagePixels() {
    let r = FrameRegion(x: 600, y: 300, width: 900, height: 600, scale: 0.5, imageWidth: 6000, imageHeight: 4000)
    #expect(r.imageRect == CGRect(x: 1200, y: 600, width: 1800, height: 1200))
    #expect(!r.isWhole)
    let fit = FrameRegion(x: 0, y: 0, width: 1800, height: 1200, scale: 0.3, imageWidth: 6000, imageHeight: 4000)
    #expect(fit.isWhole)
  }

  @Test func aDraggedRectangleIsInImagePixelsWhicheverWayItIsDrawn() {
    var z = CanvasZoom(canvas: canvas, image: image)
    // fitted at 0.3: canvas (300, 150) is image (1000, 500)
    #expect(z.imageRect(from: CGPoint(x: 300, y: 150), to: CGPoint(x: 600, y: 450))
      == CGRect(x: 1000, y: 500, width: 1000, height: 1000))
    #expect(z.imageRect(from: CGPoint(x: 600, y: 450), to: CGPoint(x: 300, y: 150))
      == CGRect(x: 1000, y: 500, width: 1000, height: 1000))
    // zoomed and panned so the top-left corner is at the canvas's center:
    // a drag across the corner keeps only the image's part
    z.actualSize()
    z.pan(by: CGVector(dx: 1e6, dy: 1e6))
    #expect(z.canvasPoint(.zero) == CGPoint(x: 900, y: 600))
    #expect(z.imageRect(from: CGPoint(x: 800, y: 500), to: CGPoint(x: 1000, y: 650))
      == CGRect(x: 0, y: 0, width: 100, height: 50))
    // all in the margin: nothing
    #expect(z.imageRect(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 400)).isEmpty)
  }

  @Test func anOutlineIsFourBarsInsideItsRectangleWithoutOverlap() {
    let bars = PickOutline.bars(CGRect(x: 10, y: 20, width: 100, height: 50), width: 2)
    #expect(bars.count == 4)
    #expect(bars.allSatisfy { CGRect(x: 10, y: 20, width: 100, height: 50).contains($0) })
    let area: CGFloat = bars.map { $0.width * $0.height }.reduce(0, +)
    #expect(area == CGFloat(100 * 50 - 96 * 46))
    // a rectangle thinner than the outline is filled, not overdrawn
    let thin = PickOutline.bars(CGRect(x: 0, y: 0, width: 3, height: 1), width: 2)
    let thinArea: CGFloat = thin.map { max($0.width, 0) * max($0.height, 0) }.reduce(0, +)
    #expect(thinArea <= 3)
  }

  // MARK: crop mode's fit (F81)

  private static let cropInsets = CanvasZoom.Insets(top: 50, left: 50, bottom: 150, right: 50)

  /// crop mode fits the image in the room its insets leave, centered there
  @Test func insetsShrinkTheFit() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.setInsets(Self.cropInsets)
    #expect(z.fitting && z.request == .fit)
    // 1700x1000 of room: 0.25, 1500x1000, centered in it
    #expect(abs(z.scale - 0.25) < 1e-12)
    let r = z.canvasRect(CGRect(origin: .zero, size: image))
    #expect(close(r.origin, CGPoint(x: 150, y: 50), 1e-9) && abs(r.width - 1500) < 1e-9)
    // a canvas resize fits again, in the same room
    z.resize(canvas: CGSize(width: 1800, height: 1400))
    #expect(abs(z.scale - 0.2833333333) < 1e-6)
    z.setInsets(.zero)
    #expect(z.canvasRect(CGRect(origin: .zero, size: image)).minY == 100)
  }

  /// zooming in from the inset fit starts where the image was: no jump
  @Test func zoomingInFromAnInsetFitKeepsThePointUnderThePointer() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.setInsets(Self.cropInsets)
    let pointer = CGPoint(x: 900, y: 500)
    let under = z.imagePoint(pointer)
    z.zoom(by: 1.05, about: pointer)
    #expect(!z.fitting)
    #expect(close(z.imagePoint(pointer), under, 1e-6))
    z.zoomOut()
    #expect(z.fitting && abs(z.scale - 0.25) < 1e-12)
  }

  /// the crop's box, which filled the canvas as the cropped image, starts
  /// the animation where it was, and ends fitted in the insets
  @Test func aRecropStartsWhereTheCroppedImageWas() {
    let before = CanvasZoom(canvas: canvas, image: CGSize(width: 3000, height: 2000))
    #expect(before.scale == 0.6)
    var after = before
    let shift = CGVector(dx: 1000, dy: 1000)
    after.recrop(image: image, shift: shift, insets: Self.cropInsets)
    #expect(after.fitting && abs(after.scale - 0.25) < 1e-12)
    let start = after.showing(scale: before.scale, origin: CGPoint(x: before.origin.x - shift.dx * before.scale,
                                                                    y: before.origin.y - shift.dy * before.scale))
    let box = CGRect(x: 1000, y: 1000, width: 3000, height: 2000)
    let r0 = after.moving(from: start, 0).canvasRect(box)
    #expect(close(r0.origin, .zero, 1e-9) && abs(r0.width - 1800) < 1e-9 && abs(r0.height - 1200) < 1e-9)
    let r1 = after.moving(from: start, 1).canvasRect(CGRect(origin: .zero, size: image))
    #expect(r1 == after.canvasRect(CGRect(origin: .zero, size: image)))
    // halfway: the image's corner halfway along its path, its size too
    let a = start.canvasRect(CGRect(origin: .zero, size: image)), b = r1
    let half = after.moving(from: start, 0.5).canvasRect(CGRect(origin: .zero, size: image))
    #expect(close(half.origin, CGPoint(x: (a.minX + b.minX) / 2, y: (a.minY + b.minY) / 2), 1e-6))
    #expect(abs(half.width - (a.width + b.width) / 2) < 1e-6)
    // an animation frame asks the engine for nothing else
    #expect(after.moving(from: start, 0.5).request == after.request)
  }

  /// zoomed in, a recrop keeps the scale on the same part of the picture
  @Test func aZoomedRecropKeepsThePicturePut() {
    var z = CanvasZoom(canvas: canvas, image: CGSize(width: 3000, height: 2000))
    z.actualSize()
    let mid = CGPoint(x: 900, y: 600)
    let under = z.imagePoint(mid)
    z.recrop(image: image, shift: CGVector(dx: 1000, dy: 1000), insets: Self.cropInsets)
    #expect(!z.fitting && z.scale == 1)
    #expect(close(z.imagePoint(mid), CGPoint(x: under.x + 1000, y: under.y + 1000), 1e-9))
  }

  /// a crop drag held at the canvas's edge while zoomed in scrolls toward
  /// it, faster further past, and stops once that edge of the image is in
  @Test func autoscrollTowardTheEdgeTheDragIsHeldAt() {
    var z = CanvasZoom(canvas: canvas, image: image)
    #expect(z.autoscroll(at: CGPoint(x: 1850, y: 600), point: 2) == .zero)
    z.actualSize()
    // in the middle: still
    #expect(z.autoscroll(at: CGPoint(x: 900, y: 600), point: 2) == .zero)
    // past the right edge: the image moves left, to show more of its right
    let right = z.autoscroll(at: CGPoint(x: 1850, y: 600), point: 2)
    #expect(right.dx < 0 && right.dy == 0)
    let further = z.autoscroll(at: CGPoint(x: 2000, y: 600), point: 2)
    #expect(further.dx < right.dx)
    // just inside the edge, within its zone: slowly
    let near = z.autoscroll(at: CGPoint(x: 1790, y: 600), point: 2)
    #expect(near.dx < 0 && near.dx > right.dx)
    // the top-left corner: right and down
    let corner = z.autoscroll(at: CGPoint(x: -10, y: -10), point: 2)
    #expect(corner.dx > 0 && corner.dy > 0)
    // capped
    #expect(abs(z.autoscroll(at: CGPoint(x: 9000, y: 600), point: 2).dx) == 3000)
    // panned to the image's right edge and past it: nothing more to show
    z.pan(by: CGVector(dx: -10000, dy: 0))
    #expect(z.autoscroll(at: CGPoint(x: 1850, y: 600), point: 2).dx == 0)
    #expect(z.autoscroll(at: CGPoint(x: -10, y: 600), point: 2).dx > 0)
  }
}

/// what the bottom bar's zoom controls show and offer
struct ZoomStateTests {
  // fits at 0.2
  var zoom = CanvasZoom(canvas: CGSize(width: 1200, height: 800), image: CGSize(width: 6000, height: 4000))

  @Test func withoutAPhotoNothingIsOffered() {
    let s = ZoomState()
    #expect(!s.hasImage && !s.isFit && !s.isActualSize && !s.canZoomIn && !s.canZoomOut)
    #expect(!CanvasZoom.stops.contains { s.allows(stop: $0) })
  }

  @Test func atFit() {
    let s = ZoomState(zoom)
    #expect(s.isFit && !s.isActualSize && s.stop == nil && s.canZoomIn)
    // an eighth and a sixth are smaller than fit
    #expect(CanvasZoom.stops.filter { s.allows(stop: $0) } == Array(CanvasZoom.stops.dropFirst(2)))
  }

  @Test mutating func eachStopIsOneOfTheMenus() {
    for stop in CanvasZoom.stops where ZoomState(zoom).allows(stop: stop) {
      zoom.zoom(toStop: stop)
      let s = ZoomState(zoom)
      #expect(zoom.scale == stop && s.stop == stop && !s.isFit && s.isActualSize == (stop == 1))
      #expect(s.canZoomIn == (stop < 4))
    }
    zoom.zoom(toStop: 1 / 8)
    #expect(ZoomState(zoom).isFit)
  }

  // a pinch: no stop has the checkmark
  @Test mutating func betweenTwoStops() {
    zoom.zoom(by: 2.1, about: CGPoint(x: 600, y: 400))
    let s = ZoomState(zoom)
    #expect(s.stop == nil && !s.isFit && !s.isActualSize)
  }

  // views read it: a pan or a pinch between stops changes nothing
  @Test mutating func aGestureLeavesItAlone() {
    zoom.zoom(by: 2.1, about: CGPoint(x: 600, y: 400))
    let s = ZoomState(zoom)
    zoom.pan(by: CGVector(dx: 20, dy: 10))
    zoom.zoom(by: 1.02, about: CGPoint(x: 600, y: 400))
    #expect(ZoomState(zoom) == s)
  }

  @Test mutating func aSmallPhotoIsAtFitAndActualSize() {
    let small = CanvasZoom(canvas: CGSize(width: 1200, height: 800), image: CGSize(width: 1200, height: 800))
    #expect(ZoomState(small).isFit && ZoomState(small).isActualSize)
  }

  @Test func titles() {
    #expect(CanvasZoom.stops.map(ZoomState.title) == ["13%", "17%", "25%", "33%", "50%", "67%", "100%", "200%", "300%", "400%"])
  }

  // how large the photo is in full is a guess until its render: placed by it,
  // the preview changed its size while the render faded in over it
  @Test func aPreviewIsWhereThePhotoIs() throws {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 30, height: 20, mipmapped: false)
    let texture = try #require(MTLCreateSystemDefaultDevice()?.makeTexture(descriptor: d))
    let photo = CGSize(width: 7032, height: 4688)
    for guess in [1.0, 0.0042, 0.002] {
      let region = FrameRegion(x: 0, y: 0, width: 30, height: 20, scale: guess, imageWidth: Int(30 / guess), imageHeight: Int(20 / guess))
      for turn in Orientation.all {
        var zoom = CanvasZoom(canvas: CGSize(width: 1800, height: 1118), image: photo)
        zoom.turn(by: turn)
        let preview = CanvasFrame(texture: texture, region: region, orientation: .none, fillsImage: true)
        let render = FrameRegion(x: 0, y: 0, width: 7032, height: 4688, scale: 1, imageWidth: 7032, imageHeight: 4688)
        let a = CanvasLayout.placement(preview, shown: turn, zoom)
        let b = CanvasLayout.placement(render, rendered: .none, shown: turn, zoom)
        #expect(a.turn == b.turn && abs(a.rect.minX - b.rect.minX) < 0.01 && abs(a.rect.minY - b.rect.minY) < 0.01
          && abs(a.rect.maxX - b.rect.maxX) < 0.01 && abs(a.rect.maxY - b.rect.maxY) < 0.01)
      }
    }
  }
}

/// a preview has the size of the render that takes its place
struct PreviewSizeTests {
  @Test(arguments: [(1024, 682), (1024, 683), (2946, 1964)])
  func isTheLibrarysWhereThePreviewOnlyRoundedIt(w: Int, h: Int) {
    let full = CGSize(width: 7032, height: 4688)
    #expect(FrameRegion(preview: w, h, full: full).imageSize == full)
    #expect(FrameRegion(preview: h, w, full: full).imageSize == CGSize(width: 4688, height: 7032))
  }

  @Test func keepsTheShapeOfACroppedOne() {
    let region = FrameRegion(preview: 1000, 800, full: CGSize(width: 6000, height: 4000))
    #expect(region.imageSize == CGSize(width: 6000, height: 4800))
    #expect(region.isWhole)
  }

  @Test func isItsOwnUntilTheLibraryKnows() {
    for full in [nil, CGSize.zero] { #expect(FrameRegion(preview: 1024, 682, full: full).imageSize == CGSize(width: 1024, height: 682)) }
  }
}
