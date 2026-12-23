import Foundation
import Testing
@testable import DarktableKit

/// crop's aspect menu (crop.c): what ratio_d and ratio_n mean, and the box
/// fitted to a ratio as it is chosen, turned round, or an edge is moved
@Suite(.serialized) @MainActor
struct CropAspectTests {
  let landscape = (width: 6000.0, height: 4000.0)
  let full: [String: Double] = ["cx": 0, "cy": 0, "cw": 1, "ch": 1, "ratio_d": -1, "ratio_n": -1]

  /// the box's width over height, in pixels
  private func ratio(_ v: [String: Double], _ input: (width: Double, height: Double)) -> Double {
    ((v["cw"]! - v["cx"]!) * input.width) / ((v["ch"]! - v["cy"]!) * input.height)
  }

  private func inside(_ v: [String: Double]) -> Bool {
    let e = 1e-12
    return v["cx"]! >= -e && v["cy"]! >= -e && v["cw"]! <= 1 + e && v["ch"]! <= 1 + e
      && v["cx"]! < v["cw"]! && v["cy"]! < v["ch"]!
  }

  @Test func readsTheParams() {
    #expect(CropAspect.preset(d: -1, n: -1) == CropAspect.freehand)
    #expect(CropAspect.preset(d: 0, n: 0) == CropAspect.freehand)
    #expect(CropAspect.preset(d: 1, n: 0)?.name == "Original image")
    #expect(CropAspect.preset(d: -1, n: 0)?.name == "Original image")
    #expect(CropAspect.preset(d: 3, n: 2)?.name == "3:2, 4x6, 35mm")
    #expect(CropAspect.preset(d: -3, n: 2)?.name == "3:2, 4x6, 35mm")
    #expect(CropAspect.preset(d: 7, n: 3) == nil)
    #expect(CropAspect.customName(d: -7, n: 3) == "7:3")
    #expect(!CropAspect.turns(d: 0, n: 0) && !CropAspect.turns(d: -1, n: -1) && !CropAspect.turns(d: 1, n: 1))
    #expect(CropAspect.turns(d: 3, n: 2) && CropAspect.turns(d: 1, n: 0))
  }

  @Test func ratiosFollowTheImage() {
    #expect(CropAspect.ratio(d: 3, n: 2, input: landscape) == 1.5)
    #expect(CropAspect.ratio(d: -3, n: 2, input: landscape) == 2.0 / 3)
    // on a portrait image the box stands up unless turned
    #expect(CropAspect.ratio(d: 3, n: 2, input: (4000, 6000)) == 2.0 / 3)
    #expect(CropAspect.ratio(d: -3, n: 2, input: (4000, 6000)) == 1.5)
    #expect(CropAspect.ratio(d: 1, n: 0, input: (6000, 4500)) == 6000.0 / 4500)
    #expect(CropAspect.ratio(d: 0, n: 0, input: landscape) == nil)
    #expect(CropAspect.ratio(d: -1, n: -1, input: landscape) == nil)
  }

  @Test func choosingFitsTheBoxCentered() throws {
    let square = try #require(CropAspect.presets.first { $0.d == 1 && $0.n == 1 })
    var v = full.merging(CropAspect.choosing(square, values: full, input: landscape)) { $1 }
    #expect(v["ratio_d"] == 1 && v["ratio_n"] == 1)
    #expect(abs(ratio(v, landscape) - 1) < 1e-12 && inside(v))
    #expect(abs(v["cx"]! - 1.0 / 6) < 1e-12 && v["cy"] == 0 && v["ch"] == 1)

    let hd = try #require(CropAspect.presets.first { $0.d == 16 && $0.n == 9 })
    v = full.merging(CropAspect.choosing(hd, values: full, input: landscape)) { $1 }
    #expect(abs(ratio(v, landscape) - 16.0 / 9) < 1e-12 && inside(v))
    #expect(v["cx"] == 0 && v["cw"] == 1 && abs(v["cy"]! + v["ch"]! - 1) < 1e-12)

    // the image's own ratio leaves a full box as it is
    let threeTwo = try #require(CropAspect.presets.first { $0.d == 3 && $0.n == 2 })
    v = full.merging(CropAspect.choosing(threeTwo, values: full, input: landscape)) { $1 }
    #expect(abs(v["cw"]! - 1) < 1e-12 && abs(v["ch"]! - 1) < 1e-12 && v["cx"] == 0 && v["cy"] == 0)

    // freehand changes only the ratio
    let free = CropAspect.choosing(CropAspect.freehand, values: v, input: landscape)
    #expect(free == ["ratio_d": 0, "ratio_n": 0])
  }

  @Test func turningRoundAndBack() throws {
    let threeTwo = try #require(CropAspect.presets.first { $0.d == 3 && $0.n == 2 })
    var v = full.merging(CropAspect.choosing(threeTwo, values: full, input: landscape)) { $1 }
    v.merge(CropAspect.turning(values: v, input: landscape)) { $1 }
    #expect(v["ratio_d"] == -3)
    #expect(abs(ratio(v, landscape) - 2.0 / 3) < 1e-12 && inside(v))
    #expect(abs(v["ch"]! - v["cy"]! - 1) < 1e-12)
    #expect(abs(v["cx"]! + v["cw"]! - 1) < 1e-12) // centered
    // a new ratio keeps the box standing
    let fourThree = try #require(CropAspect.presets.first { $0.d == 4 && $0.n == 3 })
    v.merge(CropAspect.choosing(fourThree, values: v, input: landscape)) { $1 }
    #expect(v["ratio_d"] == -4 && abs(ratio(v, landscape) - 3.0 / 4) < 1e-12 && inside(v))
    v.merge(CropAspect.turning(values: v, input: landscape)) { $1 }
    #expect(v["ratio_d"] == 4 && abs(ratio(v, landscape) - 4.0 / 3) < 1e-12 && inside(v))
  }

  @Test func anEdgeMovedKeepsTheRatio() throws {
    let threeTwo = try #require(CropAspect.presets.first { $0.d == 3 && $0.n == 2 })
    var v = full.merging(CropAspect.choosing(threeTwo, values: full, input: landscape)) { $1 }
    // the left edge in: the right edge stays, the height follows about its middle
    var moved = try #require(CropAspect.moving("cx", to: 0.2, values: v, input: landscape))
    #expect(abs(moved["cx"]! - 0.2) < 1e-12 && abs(moved["cw"]! - 1) < 1e-12)
    #expect(abs(ratio(moved, landscape) - 1.5) < 1e-12)
    #expect(abs(moved["cy"]! + moved["ch"]! - 1) < 1e-12)
    v.merge(moved) { $1 }
    // back out past where the image ends: the box stops at its edges
    moved = try #require(CropAspect.moving("cx", to: -0.1, values: v, input: landscape))
    #expect(inside(moved) && abs(ratio(moved, landscape) - 1.5) < 1e-9 && abs(moved["cw"]! - 1) < 1e-12)
    // the bottom edge up: the top stays, the width follows
    moved = try #require(CropAspect.moving("ch", to: 0.7, values: v, input: landscape))
    #expect(moved["cy"] == v["cy"] && abs(moved["ch"]! - 0.7) < 1e-12 && abs(ratio(moved, landscape) - 1.5) < 1e-12)
    // freehand: nothing to keep
    #expect(CropAspect.moving("cx", to: 0.2, values: full, input: landscape) == nil)
  }

  /// a picture turned 10 degrees in the image crop is given, as
  /// Straighten.turned lays it out, and what holds the box in it
  private func turnedPicture(_ angle: Double) throws -> (picture: [CGPoint], bounds: CGRect) {
    let r = CGRect(x: 0, y: 0, width: 6000, height: 4000)
    let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                   CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    let t = Straighten.turned(Straighten.Start(image: corners, box: r, bounds: r, angle: 0), to: angle)
    return (try #require(Straighten.picture(t.image)), t.bounds)
  }

  /// how far the box's furthest corner lies past the picture's edges, in
  /// pixels: 0 or less is inside
  private func past(_ v: [String: Double], _ picture: [CGPoint], _ bounds: CGRect) -> Double {
    let b = CropAspect.Box(v)
    let x0 = bounds.minX + b.x * bounds.width, y0 = bounds.minY + b.y * bounds.height
    let x1 = x0 + b.w * bounds.width, y1 = y0 + b.h * bounds.height
    let o = CGPoint(x: picture.map(\.x).reduce(0, +) / 4, y: picture.map(\.y).reduce(0, +) / 4)
    var worst = -Double.infinity
    for i in 0..<4 {
      let a = picture[i], c = picture[(i + 1) % 4]
      var nx = c.y - a.y, ny = -(c.x - a.x)
      let len = (nx * nx + ny * ny).squareRoot()
      nx /= len; ny /= len
      if nx * (o.x - a.x) + ny * (o.y - a.y) > 0 { nx = -nx; ny = -ny }
      for (x, y) in [(x0, y0), (x1, y0), (x1, y1), (x0, y1)] {
        worst = max(worst, nx * (x - a.x) + ny * (y - a.y))
      }
    }
    return worst
  }

  /// under a rotation, the aspect menu and X fit the box inside the turned
  /// picture, as a drag is held there (CropBox.constrained): at its ratio,
  /// about its middle. level, or already inside, the box is left as it is
  @Test func aChosenOrTurnedBoxStaysInTheTurnedPicture() throws {
    let (picture, bounds) = try turnedPicture(10)
    let input = (width: Double(bounds.width), height: Double(bounds.height))
    let threeTwo = try #require(CropAspect.presets.first { $0.d == 3 && $0.n == 2 })
    let square = try #require(CropAspect.presets.first { $0.d == 1 && $0.n == 1 })
    for preset in [threeTwo, square] {
      // the box over the whole of the bounds, empty corners and all
      let change = CropAspect.choosing(preset, values: full, input: input)
      #expect(past(full.merging(change) { $1 }, picture, bounds) > 100)
      let held = CropAspect.held(change, values: full, in: picture, bounds: bounds)
      let v = full.merging(held) { $1 }
      #expect(past(v, picture, bounds) <= 1e-6, "\(preset.name)")
      #expect(past(v, picture, bounds) > -1, "\(preset.name): as large as fits")
      let ratio = try #require(CropAspect.ratio(d: v["ratio_d"]!, n: v["ratio_n"]!, input: input))
      #expect(abs(self.ratio(v, input) - ratio) < 1e-9)
      // about the middle the menu gave it
      let given = full.merging(change) { $1 }
      #expect(abs((v["cx"]! + v["cw"]!) - (given["cx"]! + given["cw"]!)) < 1e-9)
      #expect(abs((v["cy"]! + v["ch"]!) - (given["cy"]! + given["ch"]!)) < 1e-9)
      #expect(held["ratio_d"] == change["ratio_d"] && held["ratio_n"] == change["ratio_n"])
    }
    // X: the box turned round, then held in
    let chosen = full.merging(CropAspect.held(CropAspect.choosing(threeTwo, values: full, input: input),
                                              values: full, in: picture, bounds: bounds)) { $1 }
    let turn = CropAspect.turning(values: chosen, input: input)
    #expect(past(chosen.merging(turn) { $1 }, picture, bounds) > 1)
    let turned = chosen.merging(CropAspect.held(turn, values: chosen, in: picture, bounds: bounds)) { $1 }
    #expect(turned["ratio_d"] == -3)
    #expect(past(turned, picture, bounds) <= 1e-6)
    #expect(abs(ratio(turned, input) - 2.0 / 3) < 1e-9)

    // inside already: as it was
    let small = ["cx": 0.4, "cy": 0.4, "cw": 0.6, "ch": 0.6, "ratio_d": 0, "ratio_n": 0]
    let fourThree = try #require(CropAspect.presets.first { $0.d == 4 && $0.n == 3 })
    let change = CropAspect.choosing(fourThree, values: small, input: input)
    #expect(CropAspect.held(change, values: small, in: picture, bounds: bounds) == change)
    // level: the bounds hold it, as before
    let level = CropAspect.choosing(threeTwo, values: full, input: input)
    #expect(CropAspect.held(level, values: full, in: nil, bounds: bounds) == level)
    // freehand moves no edge: nothing to hold
    let free = CropAspect.choosing(CropAspect.freehand, values: full, input: input)
    #expect(CropAspect.held(free, values: full, in: picture, bounds: bounds) == free)
  }

  /// the engine reports crop's input size, and a box fitted to 3:2 renders
  /// a 3:2 image
  @Test func rendersTheChosenRatio() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    _ = try #require(session.render())
    let size = try #require(session.moduleInputSize(op: "crop"))
    #expect(size.width > 1000 && size.height > 1000)
    let input = (width: Double(size.width), height: Double(size.height))
    let square = try #require(CropAspect.presets.first { $0.d == 1 && $0.n == 1 })
    let values = ["cx": 0.0, "cy": 0, "cw": 1, "ch": 1, "ratio_d": -1, "ratio_n": -1]
    for (name, value) in CropAspect.choosing(square, values: values, input: input) {
      #expect(session.set(op: "crop", field: name, value: value))
    }
    let frame = try #require(session.render())
    let w = Double(frame.region.imageWidth), h = Double(frame.region.imageHeight)
    #expect(abs(w / h - 1) < 0.01, "\(w) x \(h)")
  }
}
