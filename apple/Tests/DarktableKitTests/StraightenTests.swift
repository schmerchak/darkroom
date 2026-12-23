import CoreGraphics
import Foundation
import Testing
@testable import DarktableKit

private func near(_ a: CGRect, _ b: CGRect, within: Double) -> Bool {
  abs(a.minX - b.minX) <= within && abs(a.minY - b.minY) <= within
    && abs(a.maxX - b.maxX) <= within && abs(a.maxY - b.maxY) <= within
}

/// a point lies inside a convex polygon, or within `slack` of it
private func inside(_ p: CGPoint, _ polygon: [CGPoint], slack: Double = 1e-6) -> Bool {
  let o = Straighten.centroid(polygon)
  for i in polygon.indices {
    let a = polygon[i], b = polygon[(i + 1) % polygon.count]
    var nx = b.y - a.y, ny = -(b.x - a.x)
    let len = (nx * nx + ny * ny).squareRoot()
    nx /= len; ny /= len
    if nx * (o.x - a.x) + ny * (o.y - a.y) > 0 { nx = -nx; ny = -ny }
    if nx * (p.x - a.x) + ny * (p.y - a.y) > slack { return false }
  }
  return true
}

private func corners(_ r: CGRect) -> [CGPoint] {
  [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
   CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
}

/// the angle and the crop box kept inside the turned picture: pure
/// geometry (design-adjust.md 4, C4)
struct StraightenTests {
  // darktable's _calculate_straightening: the turn that levels the line,
  // or plumbs it when it is nearer upright
  @Test func aLineIsLevelledOrPlumbed() throws {
    let r = 5 * Double.pi / 180
    // falling 5 degrees to the right: turn back 5 degrees counterclockwise
    let fall = try #require(Straighten.levelling(from: .zero, to: CGPoint(x: 100 * cos(r), y: 100 * sin(r))))
    #expect(abs(fall - -5) < 1e-9)
    // the same line drawn right to left
    let back = try #require(Straighten.levelling(from: CGPoint(x: 100 * cos(r), y: 100 * sin(r)), to: .zero))
    #expect(abs(back - -5) < 1e-9)
    // nearly upright, leaning 5 degrees right at the top: counterclockwise
    // plumbs it
    let lean = try #require(Straighten.levelling(from: CGPoint(x: 0, y: 100),
                                                 to: CGPoint(x: 100 * sin(r), y: 100 - 100 * cos(r))))
    #expect(abs(lean - -5) < 1e-9)
    let other = try #require(Straighten.levelling(from: .zero, to: CGPoint(x: 100 * sin(r), y: 100 * cos(r))))
    #expect(abs(other - 5) < 1e-9)
    #expect(Straighten.levelling(from: .zero, to: CGPoint(x: 10, y: 1), shortest: 25) == nil)
  }

  @Test func theShownAngleTurnsClockwiseWhateverTheOrientation() {
    for o in Orientation.all {
      let stored = Straighten.stored(7.5, orientation: o)
      #expect(Straighten.shown(stored, orientation: o) == 7.5)
      // a mirror turns the sensor's counterclockwise the other way
      #expect(stored == (o.mirrors ? 7.5 : -7.5))
    }
    #expect(Orientation.none.mirrors == false)
    #expect(Orientation.clockwise.mirrors == false)
    #expect(Orientation.halfTurn.mirrors == false)
    #expect(Orientation.mirrored.mirrors)
    #expect(Orientation(rawValue: 4).mirrors)
  }

  @Test func theShownAngleIsReadFromThePictureCorners() {
    let rect = CGRect(x: 0, y: 0, width: 300, height: 200)
    let start = Straighten.Start(image: corners(rect), box: rect, bounds: rect, angle: 0)
    for angle in [-44.0, -12.5, 0, 3, 30] {
      let t = Straighten.turned(start, to: angle)
      #expect(abs(Straighten.shownAngle(of: t.image) - angle) < 1e-9)
      // any corner first, any way round: a quarter turn apart, the nearest
      let rolled = Array(t.image[1...] + t.image[..<1])
      #expect(abs(Straighten.shownAngle(of: rolled, near: angle) - angle) < 1e-9)
    }
  }

  // the largest box of the image's shape in a w x h picture turned by a
  // degrees, about its middle: h / (w sin a + h cos a) of it, w > h
  @Test func aWholeImageBoxShrinksToTheLargestOfItsShape() {
    let rect = CGRect(x: 0, y: 0, width: 3000, height: 2000)
    let start = Straighten.Start(image: corners(rect), box: rect, bounds: rect, angle: 0)
    for angle in [1.0, -5, 10, 30, -45] {
      let t = Straighten.turned(start, to: angle)
      let a = abs(angle) * .pi / 180
      let scale = 2000 / (3000 * sin(a) + 2000 * cos(a))
      // the margin a turned picture keeps
      #expect(abs(t.box.width - 3000 * scale) < 4, "\(angle)")
      #expect(abs(t.box.width / t.box.height - 1.5) < 1e-6)
      #expect(abs(t.box.midX - t.bounds.midX) < 1e-6 && abs(t.box.midY - t.bounds.midY) < 1e-6)
      for p in corners(t.box) { #expect(inside(p, t.image), "\(angle) \(p)") }
      // bounds hold the turned picture
      let e = Straighten.extent(t.image)
      #expect(near(e, t.bounds, within: 1e-6))
    }
  }

  @Test func turningBackGivesTheBoxItStartedWith() {
    let rect = CGRect(x: 0, y: 0, width: 3000, height: 2000)
    let box = CGRect(x: 600, y: 300, width: 1200, height: 900)
    let start = Straighten.Start(image: corners(rect), box: box, bounds: rect, angle: 0)
    let back = Straighten.turned(Straighten.Start(image: Straighten.turned(start, to: 8).image, box: box,
                                                  bounds: rect, angle: 8), to: 0)
    #expect(near(Straighten.extent(back.image), rect, within: 1e-6))
    #expect(Straighten.turned(start, to: 0).box == box)
    #expect(Straighten.turned(start, to: 0).params == ["cx": 0.2, "cy": 0.15, "cw": 0.6, "ch": 0.6])
  }

  // the box stays on what it framed: its middle turns with the picture
  @Test func anOffCenterBoxFollowsThePicture() {
    let rect = CGRect(x: 0, y: 0, width: 3000, height: 2000)
    let box = CGRect(x: 1800, y: 800, width: 600, height: 400)
    let start = Straighten.Start(image: corners(rect), box: box, bounds: rect, angle: 0)
    let t = Straighten.turned(start, to: 10)
    let a = 10 * Double.pi / 180
    let c = CGPoint(x: 1500, y: 1000), m = CGPoint(x: 2100 - 1500, y: 1000 - 1000)
    let want = CGPoint(x: c.x + m.x * cos(a) - m.y * sin(a), y: c.y + m.x * sin(a) + m.y * cos(a))
    #expect(abs(t.box.midX - want.x) < 1e-6 && abs(t.box.midY - want.y) < 1e-6)
    // small enough to fit whole
    #expect(abs(t.box.width - 600) < 1e-6 && abs(t.box.height - 400) < 1e-6)
    // fractions of the grown bounds
    let p = t.params
    #expect(abs(p["cx"]! - (t.box.minX - t.bounds.minX) / t.bounds.width) < 1e-12)
    #expect(abs(p["ch"]! - (t.box.maxY - t.bounds.minY) / t.bounds.height) < 1e-12)
  }

  // a box that a rotation made outside crop mode left in the empty
  // corners is brought inside by the next turn
  @Test func aBoxOutsideThePictureIsBroughtIn() {
    let rect = CGRect(x: 0, y: 0, width: 3000, height: 2000)
    let tilted = Straighten.turned(Straighten.Start(image: corners(rect), box: rect, bounds: rect, angle: 0), to: 6)
    let start = Straighten.Start(image: tilted.image, box: tilted.bounds, bounds: tilted.bounds, angle: 6)
    let t = Straighten.turned(start, to: 6.5)
    for p in corners(t.box) { #expect(inside(p, t.image)) }
    #expect(t.box.width > 0 && t.box.height > 0)
  }

  // something around the picture in crop's input (enlargecanvas) stays
  @Test func boundsKeepWhatSurroundsThePicture() {
    let picture = CGRect(x: 100, y: 50, width: 3000, height: 2000)
    let bounds = CGRect(x: 0, y: 0, width: 3200, height: 2100)
    let t = Straighten.turned(Straighten.Start(image: corners(picture), box: picture, bounds: bounds, angle: 0), to: 4)
    let grown = Straighten.extent(t.image)
    #expect(abs((grown.minX - t.bounds.minX) - 100) < 1e-6)
    #expect(abs((t.bounds.maxY - grown.maxY) - 50) < 1e-6)
  }

  @Test func theInsetMovesEveryEdgeIn() {
    let rect = CGRect(x: 0, y: 0, width: 300, height: 200)
    let inset = Straighten.inset(corners(rect), by: 2)
    #expect(near(Straighten.extent(inset), rect.insetBy(dx: 2, dy: 2), within: 1e-9))
  }
}

/// the engine's side: ashift's rotation as frames of crop mode show it,
/// through every orientation
@Suite(.serialized) @MainActor
struct StraightenEngineTests {
  // crop's input, which its aspect ratios are fitted to, comes with each
  // frame as the pass that made it laid it out: a draft of a new angle
  // has the new size, while the full pipe's layout still has the old
  @Test func everyFrameCarriesCropsInputAsItsPassLaidItOut() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 900, height: 600)
    let level = try #require(s.render())
    let flat = try #require(level.cropInput)
    #expect(s.moduleInputSize(op: "crop").map { [Double($0.width), Double($0.height)] } == [flat.width, flat.height])

    s.setDraft(0.25)
    s.set(op: Straighten.op, field: Straighten.field, value: 10)
    let draft = try #require(s.render())
    let turned = try #require(draft.cropInput)
    #expect(turned.width > flat.width && turned.height > flat.height)
    // what a read of the full pipe gave until it rendered again
    #expect(s.moduleInputSize(op: "crop").map { [Double($0.width), Double($0.height)] } == [flat.width, flat.height])

    s.setDraft(1)
    let full = try #require(s.render())
    #expect(full.cropInput.map { [$0.width, $0.height] } == [turned.width, turned.height])
    #expect(s.moduleInputSize(op: "crop").map { [Double($0.width), Double($0.height)] } == [turned.width, turned.height])
    // crop mode passes crop through: its input is still what it is given
    s.setCropEditing(true)
    let editing = try #require(s.render())
    #expect(editing.cropInput.map { [$0.width, $0.height] } == [turned.width, turned.height])
  }

  // flip's orientation: the image as shot, a quarter turn, and two mirrors
  @Test(arguments: [0, 5, 2, 1, 4])
  func theShownAngleIsHowThePictureTurns(orientation: Int) throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 900, height: 600)
    s.set(op: "flip", field: "orientation", value: Double(orientation))
    s.setCropEditing(true)
    let level = try #require(s.render())
    let o = level.orientation
    #expect(o.rawValue == Int32(orientation))
    let flat = try #require(level.crop)
    #expect(abs(Straighten.shownAngle(of: flat.image)) < 1e-3)
    let slack = 0.5
    #expect(near(Straighten.extent(flat.image), flat.bounds, within: slack))

    s.set(op: Straighten.op, field: Straighten.field, value: Straighten.stored(5, orientation: o))
    let turned = try #require(s.render())
    let crop = try #require(turned.crop)
    #expect(abs(Straighten.shownAngle(of: crop.image) - 5) < 0.05, "\(o)")
    // the picture is all of crop's input it reaches, and turned grows it
    #expect(near(Straighten.extent(crop.image), crop.bounds, within: slack + 1))
    #expect(crop.bounds.width > flat.bounds.width)
  }

  // what Straighten.turned works out is where the engine puts the
  // picture, and the box it makes the params of lies inside it
  @Test(arguments: [0, 6])
  func theTurnedBoxIsWhereTheEngineDrawsIt(orientation: Int) throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 900, height: 600)
    s.set(op: "flip", field: "orientation", value: Double(orientation))
    s.setCropEditing(true)
    let first = try #require(s.render())
    let o = first.orientation
    let start = Straighten.Start(try #require(first.crop), near: 0)
    for angle in [8.0, -20] {
      let t = Straighten.turned(start, to: angle)
      s.batch {
        s.set(op: Straighten.op, field: Straighten.field, value: Straighten.stored(angle, orientation: o))
        for (k, v) in t.params { s.set(op: "crop", field: k, value: v) }
      }
      let frame = try #require(s.render())
      let crop = try #require(frame.crop)
      // the engine lays the new image out from 0; the prediction keeps
      // the old one's place
      let slack = 1.5
      let (dx, dy) = (crop.bounds.minX - t.bounds.minX, crop.bounds.minY - t.bounds.minY)
      for (a, b) in zip(crop.image, t.image) {
        #expect(abs(a.x - b.x - dx) < slack && abs(a.y - b.y - dy) < slack, "\(angle) \(a) \(b)")
      }
      #expect(abs(crop.bounds.width - t.bounds.width) < 1.5 && abs(crop.bounds.height - t.bounds.height) < 1.5)
      #expect(near(crop.box, t.box.offsetBy(dx: dx, dy: dy), within: 2), "\(crop.box) \(t.box)")
      for p in corners(crop.box) { #expect(inside(p, crop.image, slack: 0.5), "\(angle) \(p)") }
    }
  }

  // C4's render test: 5 degrees on a mirrored image is the upright
  // image at -5 degrees, mirrored: the angle shown turns the picture
  // clockwise either way
  @Test func aMirroredImageTurnsAsShown() throws {
    func render(_ orientation: Int, shown: Double) throws -> Frame {
      let s = try #require(Fixture.engine.open(path: Fixture.raw))
      s.setViewport(width: 600, height: 400)
      s.set(op: "flip", field: "orientation", value: Double(orientation))
      s.set(op: Straighten.op, field: Straighten.field,
            value: Straighten.stored(shown, orientation: Orientation(rawValue: Int32(orientation))))
      return try #require(s.render())
    }
    let mirrored = try render(2, shown: 5)
    let upright = try render(0, shown: -5)
    try #require(mirrored.width == upright.width && mirrored.height == upright.height)
    let w = upright.width, h = upright.height
    var worst: Float = 0, total: Double = 0
    for y in 0..<h {
      for x in 0..<w {
        let a = (y * w + x) * 4, b = (y * w + (w - 1 - x)) * 4
        for c in 0..<3 {
          let d = abs(mirrored.pixels[a + c] - upright.pixels[b + c])
          worst = max(worst, d)
          total += Double(d)
        }
      }
    }
    // resampled from mirrored pixels, the two differ a little everywhere,
    // most along mire1's sharp lines (measured: 0.025 mean)
    let mean = total / Double(w * h * 3)
    #expect(mean < 0.05, "mean \(mean) worst \(worst)")
    // and they differ from the upright image turned the same way as shown
    let wrong = try render(0, shown: 5)
    var off = 0.0
    for y in 0..<h {
      for x in 0..<w {
        let a = (y * w + x) * 4, b = (y * w + (w - 1 - x)) * 4
        for c in 0..<3 { off += Double(abs(mirrored.pixels[a + c] - wrong.pixels[b + c])) }
      }
    }
    // (measured: 0.18 mean)
    #expect(off / Double(w * h * 3) > 4 * mean)
  }

  /// a level picture leaves the box to the bounds; a turned one holds it,
  /// a pixel inside its edges as the angle's box is
  @Test func theBoxIsHeldToATurnedPictureOnly() {
    let level = [CGPoint(x: 0, y: 0), CGPoint(x: 600, y: 0), CGPoint(x: 600, y: 400), CGPoint(x: 0, y: 400)]
    #expect(Straighten.picture(level) == nil)
    let start = Straighten.Start(image: level, box: CGRect(x: 0, y: 0, width: 600, height: 400),
                                 bounds: CGRect(x: 0, y: 0, width: 600, height: 400), angle: 0)
    let t = Straighten.turned(start, to: 5)
    let held = Straighten.picture(t.image)
    #expect(held?.count == 4)
    // the angle's own box fits inside what holds a dragged one
    if let held { #expect(CropBox.inside(t.box, CropBox.halfPlanes(held), tolerance: 1e-6)) }
  }
}
