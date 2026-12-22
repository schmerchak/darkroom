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
