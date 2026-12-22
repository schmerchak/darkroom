import Foundation
import Testing
@testable import DarktableKit

/// tint shown as Lightroom shows it: 0 at darktable's neutral (tint 1),
/// magenta positive, green negative, on a scale where equal steps either
/// way move the light's color equally far (CIE 1960 uv, 3000 per unit, as
/// Adobe's tint), while darktable's multiplier stays what is stored
struct SignedTintTests {
  /// the reference light's chromaticity (u, v) as darktable's tint changes
  /// it: temperature.c _temperature_tint_to_XYZ() divides Y by the tint
  func uv(_ tint: Double) -> (Double, Double) {
    let x = 0.95047, y = 1 / tint, z = 1.08883
    let d = x + 15 * y + 3 * z
    return (4 * x / d, 6 * y / d)
  }

  func distance(_ a: Double, _ b: Double) -> Double {
    let (u0, v0) = uv(a), (u1, v1) = uv(b)
    return hypot(u1 - u0, v1 - v0)
  }

  @Test func neutralIsZeroBothWays() {
    #expect(WhiteBalance.signedTint(1) == 0)
    #expect(WhiteBalance.tint(signed: 0) == 1)
    #expect(WhiteBalance.signedTint(WhiteBalance.neutralTint) == 0)
  }

  @Test func magentaIsPositiveAndGreenNegative() {
    // darktable: lower than 1 is magenta, higher green
    #expect(WhiteBalance.signedTint(0.8) > 0)
    #expect(WhiteBalance.signedTint(1.25) < 0)
    // and the scale runs one way over the whole range
    var last = Double.infinity
    for t in stride(from: WhiteBalance.tints.lowerBound, through: WhiteBalance.tints.upperBound, by: 0.01) {
      let s = WhiteBalance.signedTint(t)
      #expect(s < last)
      last = s
    }
  }

  @Test func storedTintsGoThereAndBack() {
    for t in stride(from: WhiteBalance.tints.lowerBound, through: WhiteBalance.tints.upperBound, by: 0.0137) {
      let back = WhiteBalance.tint(signed: WhiteBalance.signedTint(t))
      #expect(abs(back - t) <= 1e-12 * t, "\(t) -> \(back)")
    }
    for s in stride(from: -500.0, through: 500.0, by: 0.7) {
      let back = WhiteBalance.signedTint(WhiteBalance.tint(signed: s))
      #expect(abs(back - s) <= 1e-9, "\(s) -> \(back)")
    }
  }

  @Test func equalStepsMoveTheLightEquallyFar() {
    for s in [1.0, 10, 50, 150, 400] {
      let magenta = distance(1, WhiteBalance.tint(signed: s))
      let green = distance(1, WhiteBalance.tint(signed: -s))
      #expect(abs(magenta - green) < 1e-12, "\(s)")
      // 3000 units per unit of uv distance, as Adobe's tint
      #expect(abs(magenta * 3000 - s) < 1e-9, "\(s)")
    }
  }

  @Test func typedValuesRoundTrip() throws {
    let format = WhiteBalance.signedTintFormat(locale: Locale(identifier: "en_US"))
    for (typed, shown) in [("+12.5", "+12.5"), ("12.5", "+12.5"), ("-40", "-40.0"), ("0", "0.0"),
                           ("150", "+150.0"), ("-150.0", "-150.0"), ("\u{2212}7.3", "-7.3")] {
      let stored = WhiteBalance.tint(signed: try format.parseStrategy.parse(typed))
      #expect(WhiteBalance.tints.contains(stored))
      #expect(format.format(WhiteBalance.signedTint(stored)) == shown, "\(typed)")
    }
    // a value shown and typed back lands within darktable's own
    // precision for tint (three decimals)
    for t in stride(from: WhiteBalance.tints.lowerBound, through: WhiteBalance.tints.upperBound, by: 0.001) {
      let text = format.format(WhiteBalance.signedTint(t))
      let back = WhiteBalance.tint(signed: try format.parseStrategy.parse(text))
      #expect(abs(back - t) < 0.0005, "\(t) shown as \(text)")
    }
  }

  @Test func theSliderSpansLightroomsRangeAndTypingDarktables() {
    #expect(WhiteBalance.signedTintSlider == -150...150)
    let limits = WhiteBalance.signedTintLimits
    #expect(abs(limits.lowerBound - WhiteBalance.signedTint(WhiteBalance.tints.upperBound)) < 1e-9)
    #expect(abs(limits.upperBound - WhiteBalance.signedTint(WhiteBalance.tints.lowerBound)) < 1e-9)
    #expect(limits.contains(-150) && limits.contains(150))
    // darktable's limits land nearly symmetric on this scale
    #expect(abs(limits.lowerBound + limits.upperBound) < 0.1 * limits.upperBound)
  }
}
