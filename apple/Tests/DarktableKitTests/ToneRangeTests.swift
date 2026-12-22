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
