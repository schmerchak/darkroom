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

  // an area picked before is told apart by its dashes, not by fading: at
  // 45% and 30% it was 1.4:1 on a light gray
  @Test func aPickedAreaIsDashedAtTheSameContrast() {
    let r = CGRect(x: 0, y: 0, width: 100, height: 40)
    let solid = PickOutline.bars(r, width: 2)
    let dashed = PickOutline.bars(r, width: 2, dash: 6)
    #expect(dashed.count > solid.count)
    #expect(dashed.allSatisfy { r.contains($0) })
    func area(_ bars: [CGRect]) -> CGFloat { bars.map { $0.width * $0.height }.reduce(0, +) }
    // about half the outline is drawn, and the corners are
    #expect(abs(area(dashed) / area(solid) - 0.5) < 0.15)
    #expect(dashed.contains { $0.minX == 0 && $0.minY == 0 })
    #expect(dashed.contains { $0.maxX == 100 && $0.maxY == 40 })
  }
}
