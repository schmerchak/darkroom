import CoreGraphics
import Testing
@testable import DarktableKit

private func near(_ a: CGRect, _ b: CGRect, within: Double = 1e-6) -> Bool {
  abs(a.minX - b.minX) <= within && abs(a.minY - b.minY) <= within
    && abs(a.maxX - b.maxX) <= within && abs(a.maxY - b.maxY) <= within
}

/// the crop box dragged on the canvas: crop.c's _gui_get_grab, mouse_moved
/// and _aspect_apply, in image pixels
struct CropBoxTests {
  let bounds = CGRect(x: 0, y: 0, width: 6000, height: 4000)
  let box = CGRect(x: 1000, y: 1000, width: 3000, height: 2000)
  let reach = CropBox.Reach(outside: 30, inside: 60)

  @Test func grabsEdgesCornersAndTheInside() {
    #expect(CropBox.grab(at: CGPoint(x: 2500, y: 2000), box: box, reach: reach) == .move)
    #expect(CropBox.grab(at: CGPoint(x: 1010, y: 2000), box: box, reach: reach) == .left)
    // a little outside still grabs the edge, as Lightroom's handles do
    #expect(CropBox.grab(at: CGPoint(x: 980, y: 2000), box: box, reach: reach) == .left)
    #expect(CropBox.grab(at: CGPoint(x: 3990, y: 2000), box: box, reach: reach) == .right)
    #expect(CropBox.grab(at: CGPoint(x: 2500, y: 1020), box: box, reach: reach) == .top)
    #expect(CropBox.grab(at: CGPoint(x: 2500, y: 3010), box: box, reach: reach) == .bottom)
    #expect(CropBox.grab(at: CGPoint(x: 990, y: 990), box: box, reach: reach) == [.left, .top])
    #expect(CropBox.grab(at: CGPoint(x: 3995, y: 2995), box: box, reach: reach) == [.right, .bottom])
    // past the reach: nothing
    #expect(CropBox.grab(at: CGPoint(x: 900, y: 2000), box: box, reach: reach) == nil)
  }

  /// a small box keeps its middle for moving: an edge's reach inside is at
  /// most a third of the box (crop.c:1556 takes half)
  @Test func aSmallBoxKeepsItsMiddle() {
    let small = CGRect(x: 1000, y: 1000, width: 90, height: 90)
    #expect(CropBox.grab(at: CGPoint(x: 1045, y: 1045), box: small, reach: reach) == .move)
    #expect(CropBox.grab(at: CGPoint(x: 1010, y: 1045), box: small, reach: reach) == .left)
  }

  @Test func movingKeepsTheBoxInTheImage() {
    let moved = CropBox.dragged(.move, start: box, by: CGVector(dx: 500, dy: -200), bounds: bounds)
    #expect(near(moved, box.offsetBy(dx: 500, dy: -200)))
    let far = CropBox.dragged(.move, start: box, by: CGVector(dx: 9000, dy: -9000), bounds: bounds)
    #expect(near(far, CGRect(x: 3000, y: 0, width: 3000, height: 2000)))
  }

  @Test func edgesFollowThePointerFreehand() {
    let r = CropBox.dragged(.right, start: box, by: CGVector(dx: 400, dy: 300), bounds: bounds)
    #expect(near(r, CGRect(x: 1000, y: 1000, width: 3400, height: 2000)))
    let tl = CropBox.dragged([.left, .top], start: box, by: CGVector(dx: -300, dy: 200), bounds: bounds)
    #expect(near(tl, CGRect(x: 700, y: 1200, width: 3300, height: 1800)))
    // held in the image
    let out = CropBox.dragged(.left, start: box, by: CGVector(dx: -5000, dy: 0), bounds: bounds)
    #expect(near(out, CGRect(x: 0, y: 1000, width: 4000, height: 2000)))
    // never smaller than crop's least (crop.c MIN_CROP_SIZE, 1%)
    let tiny = CropBox.dragged(.right, start: box, by: CGVector(dx: -5000, dy: 0), bounds: bounds)
    #expect(abs(tiny.width - 60) < 1e-6 && tiny.minX == 1000)
  }

  /// with a ratio, an edge moves the sides across it about their middle
  /// (_aspect_apply GRAB_HORIZONTAL); a corner keeps the opposite one
  @Test func aRatioHoldsTheShape() {
    let r = CropBox.dragged(.right, start: box, by: CGVector(dx: 600, dy: 0), bounds: bounds, ratio: 1.5)
    #expect(near(r, CGRect(x: 1000, y: 1000 - 200, width: 3600, height: 2400)))
    let c = CropBox.dragged([.right, .bottom], start: box, by: CGVector(dx: 300, dy: 600), bounds: bounds, ratio: 1.5)
    #expect(abs(c.width / c.height - 1.5) < 1e-9)
    #expect(c.minX == 1000 && c.minY == 1000)
    // the pointer's box averaged onto the ratio: (3300, 2600) ->
    // w = (2600 * 1.5 + 3300) / 2
    #expect(abs(c.width - 3600) < 1e-9)
    let tl = CropBox.dragged([.left, .top], start: box, by: CGVector(dx: -300, dy: -100), bounds: bounds, ratio: 1.5)
    #expect(abs(tl.maxX - 4000) < 1e-9 && abs(tl.maxY - 3000) < 1e-9)
    #expect(abs(tl.width / tl.height - 1.5) < 1e-9)
  }

  /// the shape is kept where the image ends: the box shrinks instead
  @Test func aRatioStaysInsideTheImage() {
    let big = CropBox.dragged([.right, .bottom], start: box, by: CGVector(dx: 5000, dy: 5000), bounds: bounds, ratio: 1.5)
    #expect(abs(big.width / big.height - 1.5) < 1e-6)
    #expect(big.maxX <= 6000 + 1e-6 && big.maxY <= 4000 + 1e-6)
    #expect(big.minX == 1000 && big.minY == 1000)
    let up = CropBox.dragged(.top, start: box, by: CGVector(dx: 0, dy: -5000), bounds: bounds, ratio: 1.5)
    #expect(abs(up.width / up.height - 1.5) < 1e-6)
    #expect(bounds.insetBy(dx: -1e-6, dy: -1e-6).contains(up))
  }

  /// Option: about the middle, as Lightroom's Option-drag
  @Test func optionResizesAboutTheMiddle() {
    let r = CropBox.dragged(.right, start: box, by: CGVector(dx: 200, dy: 0), bounds: bounds, aboutCenter: true)
    #expect(near(r, CGRect(x: 800, y: 1000, width: 3400, height: 2000)))
    // with a ratio: scaled about the middle (crop.c:1782-1828)
    let k = CropBox.dragged([.right, .bottom], start: box, by: CGVector(dx: 300, dy: 0), bounds: bounds,
                            ratio: 1.5, aboutCenter: true)
    #expect(abs(k.midX - box.midX) < 1e-6 && abs(k.midY - box.midY) < 1e-6)
    #expect(abs(k.width / k.height - 1.5) < 1e-9)
    #expect(k.width > box.width)
  }

  @Test func nudgesStayInTheImage() {
    #expect(near(CropBox.nudged(box, by: CGVector(dx: 10, dy: -10), bounds: bounds), box.offsetBy(dx: 10, dy: -10)))
    #expect(near(CropBox.nudged(box, by: CGVector(dx: -5000, dy: 0), bounds: bounds),
                 CGRect(x: 0, y: 1000, width: 3000, height: 2000)))
  }

  @Test func thirds() {
    let lines = CropBox.thirds(CGRect(x: 0, y: 0, width: 300, height: 90))
    #expect(lines.vertical == [100, 200])
    #expect(lines.horizontal == [30, 60])
  }

  /// the readout while the box is held: whole pixels, brought down to a
  /// small ratio's aligners as darktable's commit does (crop.c:1630-1647)
  @Test func theSizeReadoutIsWhatTheCropWillBe() {
    let box = CGRect(x: 10.5, y: 20.25, width: 6210.6, height: 4140.1)
    // freehand: floored
    #expect(CropBox.pixelSize(box, d: 0, n: 0) == (6210, 4140))
    // 3:2 (ratio_d 3, ratio_n 2): 6210 is a multiple of 3, 4140 of 2
    #expect(CropBox.pixelSize(box, d: 3, n: 2) == (6210, 4140))
    // 16:9: down to multiples of 16 and 9
    #expect(CropBox.pixelSize(CGRect(x: 0, y: 0, width: 1601, height: 901), d: 16, n: 9) == (1600, 900))
    // 65:24 has aligners past 16: as is
    #expect(CropBox.pixelSize(CGRect(x: 0, y: 0, width: 6501, height: 2401), d: 65, n: 24) == (6501, 2401))
    // 4:3 on 1001 x 751: down to 1000 x 750
    #expect(CropBox.pixelSize(CGRect(x: 0, y: 0, width: 1001.9, height: 751.2), d: 4, n: 3) == (1000, 750))
    // portrait: the aligners swap (width < height)
    #expect(CropBox.pixelSize(CGRect(x: 0, y: 0, width: 751, height: 1001), d: 4, n: 3) == (750, 1000))
    // a negative ratio_d (portrait in crop's params) aligns as its size
    #expect(CropBox.pixelSize(CGRect(x: 0, y: 0, width: 751, height: 1001), d: -4, n: 3) == (750, 1000))
    #expect(CropBox.sizeText((6210, 4140)) == "6210 \u{00D7} 4140")
  }
}
