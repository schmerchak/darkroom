import Foundation
import Testing
@testable import DarktableKit

/// what darktable moves with a tone mapper's scene range (gui_changed):
/// what Adjust's Whites and Blacks, and the module rows, set together
struct ToneRangeTests {
  // filmicrgb.c:4640-4674 and _compute_output_power (:2591-2601): with auto
  // hardness, a new white or black recomputes the hardness
  @Test func filmicRecomputesItsHardnessWhileAuto() throws {
    let values: [String: Double] = ["black_point_source": -8, "white_point_source": 4, "grey_point_target": 18.45,
                                    "auto_hardness": 1, "output_power": 4]
    let moved = try #require(ToneRange.moving("white_point_source", of: "filmicrgb", to: 3, values: values))
    #expect(moved["white_point_source"] == 3)
    let power = try #require(moved["output_power"])
    #expect(abs(power - log(0.1845) / log(8.0 / 11.0)) < 1e-9)
    // clamped to the parameter's 1...10 (filmicrgb.c:181)
    let steep = try #require(ToneRange.moving("black_point_source", of: "filmicrgb", to: -0.1, values: values))
    #expect(steep["output_power"] == 1)
    // an end past the other, which no slider sets, computes no hardness
    let crossed = try #require(ToneRange.moving("black_point_source", of: "filmicrgb", to: 5, values: values))
    #expect(crossed == ["black_point_source": 5])
    // set by hand: left alone
    var manual = values
    manual["auto_hardness"] = 0
    #expect(ToneRange.moving("white_point_source", of: "filmicrgb", to: 3, values: manual) == nil)
  }

  // agx.c:1115-1134, 1926-1941: the pivot stays at the same scene
  // exposure, so moving an end does not move the middle
  @Test func agxKeepsItsPivotAtTheSameExposure() throws {
    let values: [String: Double] = ["range_black_relative_ev": -10, "range_white_relative_ev": 6.5,
                                    "curve_pivot_x": 10.0 / 16.5]
    let moved = try #require(ToneRange.moving("range_black_relative_ev", of: "agx", to: -12, values: values))
    #expect(moved["range_black_relative_ev"] == -12)
    let x = try #require(moved["curve_pivot_x"])
    #expect(abs(-12 + x * 18.5 - 0) < 1e-9)
    // a pivot outside the new range is held at its end
    let past = try #require(ToneRange.moving("range_white_relative_ev", of: "agx", to: 0.1,
                                             values: ["range_black_relative_ev": -10, "range_white_relative_ev": 6.5,
                                                      "curve_pivot_x": 0.9]))
    #expect(past["curve_pivot_x"] == 1)
  }

  @Test func otherSettingsMoveAlone() {
    #expect(ToneRange.moving("display_black_target", of: "sigmoid", to: 0.5, values: [:]) == nil)
    #expect(ToneRange.moving("curve_pivot_x", of: "agx", to: 0.5, values: ["range_black_relative_ev": -10]) == nil)
  }
}

/// Adjust's Whites under AgX, as Lightroom's (F77): darktable's white
/// relative exposure moved the top of this ARW by under 1 level between
/// 5 and 13 EV, as the image's brightest tones sit about 1.5 EV over the
/// pivot, on AgX's straight stretch
struct AgxWhitesTests {
  typealias W = Adjust.AgxEnd
  let values: [String: Double] = ["range_black_relative_ev": -10, "range_white_relative_ev": 6.5,
                                  "curve_pivot_x": 10.0 / 16.5, "curve_shoulder_power": 3.3]
  var whites: W { W(.white, end: 6.5, power: 3.3) }

  private func pivotEV(_ v: [String: Double]) -> Double {
    v["range_black_relative_ev"]! + v["curve_pivot_x"]! * (v["range_white_relative_ev"]! - v["range_black_relative_ev"]!)
  }

  @Test func zeroIsTheImagesDefaults() {
    #expect(whites.position(values) == 0)
    let set = whites.setting(0, values: values)
    #expect(set["range_white_relative_ev"] == 6.5)
    #expect(set["curve_shoulder_power"] == 3.3)
  }

  // "+" brings the white down toward the pivot, held at its exposure, so
  // the midtones stay; +100% puts it 1 EV over the pivot. the steps are
  // even in 1 / (white - pivot), which is how far along the shoulder a
  // tone sits
  @Test func plusBringsTheWhiteDownToTheImage() throws {
    let full = whites.setting(1, values: values)
    #expect(abs(full["range_white_relative_ev"]! - 1) < 1e-9)
    #expect(full["curve_shoulder_power"] == 3.3)
    var after = values
    after.merge(full) { $1 }
    #expect(abs(pivotEV(after) - 0) < 1e-9)
    let half = whites.setting(0.5, values: values)
    #expect(abs(1 / half["range_white_relative_ev"]! - (1 / 6.5 + 0.5 * (1 - 1 / 6.5))) < 1e-9)
  }

  // "-" softens the shoulder, which darkens the top and leaves the pivot
  // and its slope: -100% is a power of 0.5, in even steps of its log
  @Test func minusSoftensTheShoulder() {
    let set = whites.setting(-1, values: values)
    #expect(abs(set["curve_shoulder_power"]! - 0.5) < 1e-9)
    #expect(set["range_white_relative_ev"] == 6.5)
    #expect(abs(whites.setting(-0.5, values: values)["curve_shoulder_power"]! - (3.3 * 0.5).squareRoot()) < 1e-9)
  }

  @Test func aPositionReadsBack() {
    for p in [-1, -0.4, 0, 0.25, 0.7, 1.0] {
      var after = values
      after.merge(whites.setting(p, values: values)) { $1 }
      #expect(abs(whites.position(after) - p) < 1e-9, "\(p)")
    }
    // the module's own rows can go past either end
    var past = values
    past["curve_shoulder_power"] = 0.1
    #expect(whites.position(past) == -1)
    past = values
    past["range_white_relative_ev"] = 12
    #expect(whites.position(past) == 0)
  }
}

/// Adjust's Blacks under AgX, Whites' mirror (F80): "-" brings the black
/// up toward the pivot, held at its exposure, and crushes the shadows;
/// "+" softens the toe, which lifts them. on the ARW, darktable's black
/// relative exposure lifted its darkest 1% from 2.9 to only 6.3 levels
/// between -10 and -20 EV
struct AgxBlacksTests {
  typealias B = Adjust.AgxEnd
  let values: [String: Double] = ["range_black_relative_ev": -10, "range_white_relative_ev": 6.5,
                                  "curve_pivot_x": 10.0 / 16.5, "curve_toe_power": 1.5]
  var blacks: B { B(.black, end: -10, power: 1.5) }

  private func pivotEV(_ v: [String: Double]) -> Double {
    v["range_black_relative_ev"]! + v["curve_pivot_x"]! * (v["range_white_relative_ev"]! - v["range_black_relative_ev"]!)
  }

  @Test func zeroIsTheImagesDefaults() {
    #expect(blacks.position(values) == 0)
    let set = blacks.setting(0, values: values)
    #expect(set["range_black_relative_ev"] == -10)
    #expect(set["curve_toe_power"] == 1.5)
  }

  // -100% puts the black 4 EV under the pivot, which stays at its scene
  // exposure; the steps are even in 1 / (pivot - black)
  @Test func minusBringsTheBlackUpToTheImage() {
    let full = blacks.setting(-1, values: values)
    #expect(abs(full["range_black_relative_ev"]! - -4) < 1e-9)
    #expect(full["curve_toe_power"] == 1.5)
    var after = values
    after.merge(full) { $1 }
    #expect(abs(pivotEV(after) - 0) < 1e-9)
    let half = blacks.setting(-0.5, values: values)
    #expect(abs(-1 / half["range_black_relative_ev"]! - (1 / 10.0 + 0.5 * (1 / 4.0 - 1 / 10.0))) < 1e-9)
  }

  // "+" softens the toe: +100% is a power of 0.5, in even steps of its log
  @Test func plusSoftensTheToe() {
    let set = blacks.setting(1, values: values)
    #expect(abs(set["curve_toe_power"]! - 0.5) < 1e-9)
    #expect(set["range_black_relative_ev"] == -10)
    #expect(abs(blacks.setting(0.5, values: values)["curve_toe_power"]! - (1.5 * 0.5).squareRoot()) < 1e-9)
  }

  @Test func aPositionReadsBack() {
    for p in [-1, -0.4, 0, 0.25, 0.7, 1.0] {
      var after = values
      after.merge(blacks.setting(p, values: values)) { $1 }
      #expect(abs(blacks.position(after) - p) < 1e-9, "\(p)")
    }
    // the module's own rows can go past either end
    var past = values
    past["curve_toe_power"] = 0.1
    #expect(blacks.position(past) == 1)
    past = values
    past["range_black_relative_ev"] = -15
    #expect(blacks.position(past) == 0)
  }
}
