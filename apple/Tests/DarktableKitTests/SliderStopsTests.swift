import Testing
@testable import DarktableKit

struct SliderStopsTests {
  // SwiftUI lays out a tick mark per step, at a cost that grows faster than
  // their number: rawprepare's crop sliders (0...65535) hung the main thread
  @Test func aWideIntegerRangeHasNoMarks() {
    #expect(SliderStops.step(for: 0...65535) == nil)
    #expect(SliderStops.step(for: 0...2048) == nil)
    #expect(SliderStops.step(for: 0...500) == nil)
  }

  @Test func aFewStopsAreMarked() {
    #expect(SliderStops.step(for: 3...11) == 1)
    #expect(SliderStops.step(for: 1...25) == 1)
    #expect(SliderStops.step(for: -9...9) == 1)
    #expect(SliderStops.step(for: 1...26) == nil)
  }

  @Test func anUnmarkedSliderStillGivesWholeNumbersInRange() {
    #expect(SliderStops.snap(41.4, in: 0...65535) == 41)
    #expect(SliderStops.snap(41.5, in: 0...65535) == 42)
    #expect(SliderStops.snap(-0.3, in: 0...65535) == 0)
    #expect(SliderStops.snap(70000, in: 0...65535) == 65535)
  }
}
