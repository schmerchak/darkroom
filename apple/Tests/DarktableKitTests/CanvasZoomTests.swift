import CoreGraphics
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

  @Test func panIsClampedToTheImage() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.actualSize()
    #expect(z.center == CGPoint(x: 3000, y: 2000))
    z.pan(by: CGVector(dx: 100, dy: -50))
    // content follows the fingers: the image moves right, so the view
    // looks further left
    #expect(z.center == CGPoint(x: 2900, y: 2050))
    z.pan(by: CGVector(dx: 1e6, dy: 1e6))
    #expect(z.center == CGPoint(x: 900, y: 600))
    #expect(z.canvasPoint(.zero) == .zero)
    z.pan(by: CGVector(dx: -1e6, dy: -1e6))
    #expect(z.canvasPoint(CGPoint(x: 6000, y: 4000)) == CGPoint(x: 1800, y: 1200))
  }

  @Test func panDoesNothingAtFit() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.pan(by: CGVector(dx: 300, dy: 300))
    #expect(z.center == CGPoint(x: 3000, y: 2000))
    #expect(z.fitting)
  }

  @Test func anImageSmallerThanTheCanvasStaysCenteredOnThatAxis() {
    // a panorama: zoomed until it fills the width, its height still fits
    var z = CanvasZoom(canvas: canvas, image: CGSize(width: 12000, height: 2000))
    z.zoom(to: 0.5, about: CGPoint(x: 900, y: 600))
    z.pan(by: CGVector(dx: 0, dy: 500))
    #expect(z.center.y == 1000)
    #expect(z.canvasPoint(.zero).y == 100)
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

  @Test func punchFromPastActualSizeFits() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoom(to: 3, about: .zero)
    z.punch(at: .zero)
    #expect(z.fitting)
  }

  @Test func actualSizeLandsOnWholePixels() {
    var z = CanvasZoom(canvas: CGSize(width: 1801, height: 1199), image: image)
    z.actualSize()
    z.pan(by: CGVector(dx: 0.37, dy: 0.61))
    let p = z.canvasPoint(CGPoint(x: 1234, y: 987))
    #expect(p.x == p.x.rounded() && p.y == p.y.rounded())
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
}
