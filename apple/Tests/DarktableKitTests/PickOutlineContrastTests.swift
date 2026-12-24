import CoreGraphics
import Testing
@testable import DarktableKit

struct PickOutlineContrastTests {
  /// over a gray of linear luminance `bg`, the better of the outline's two
  /// lines against it: one of them has to stand out wherever it is drawn
  private func worst(_ light: SIMD4<Float>, _ dark: SIMD4<Float>) -> Double {
    (0...1000).map { i -> Double in
      let bg = Double(i) / 1000
      let l = Double(light.w) * Double(light.x) + (1 - Double(light.w)) * bg
      let d = Double(dark.w) * Double(dark.x) + (1 - Double(dark.w)) * bg
      return max(Contrast.ratio(luminance: l, bg), Contrast.ratio(luminance: d, bg))
    }.min()!
  }

  @Test func anOutlineStandsOutAtThreeToOneOnAnyGray() {
    #expect(worst(PickOutline.light, PickOutline.dark) >= 3)
  }
}
