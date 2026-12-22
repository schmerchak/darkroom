import Foundation
import Testing
@testable import DarktableKit

/// color harmonizer's anchor hue is stored as a darktable UCS hue, 0 to 1,
/// and shown and applied as degrees on the RYB wheel (colorharmonizer.c:
/// 1213 shows it, 279-281 rounds it to whole degrees for processing)
struct AnchorHueTests {
  @Test func everyWholeDegreeComesBackAsItself() {
    for degrees in 0..<360 {
      // the param is a float
      let stored = Double(Float(AnchorHue.stored(degrees: Double(degrees))))
      let shown = AnchorHue.degrees(stored: stored)
      #expect(abs(shown - Double(degrees)) < 0.01, "\(degrees)° shows as \(shown)°")
      #expect(AnchorHue.applied(stored: stored) == degrees)
      #expect((0..<1).contains(stored))
    }
  }

  @Test func aStoredValueShownAndSetAgainStaysPut() {
    // darktable's default, values its own slider writes (a 1/720 grid), and
    // arbitrary ones
    for stored in [0.1, 0.0, 0.5, 0.999, 0.25, 0.123456] + (0..<720).map({ Double($0) / 720 }) {
      let back = AnchorHue.stored(degrees: AnchorHue.degrees(stored: stored))
      // around the circle: 0.9999 and 0 are neighbors
      let d = abs(back - stored)
      #expect(min(d, 1 - d) < 2e-5, "\(stored) comes back as \(back)")
    }
  }

  @Test func theDefaultShowsAsDarktableShowsIt() {
    // UCS 0.1 is a teal, about 228° on the RYB wheel; shown in the whole
    // degrees processing applies
    let shown = AnchorHue.degrees(stored: 0.1)
    #expect((0..<360).contains(shown))
    #expect(AnchorHue.format(stored: 0.1) == "\(AnchorHue.applied(stored: 0.1))°")
  }

  @Test func theTrackIsPaintedFromTheModulesOwnHues() {
    // RYB: 0° red, 120° yellow, 240° blue
    let red = AnchorHue.color(degrees: 0), yellow = AnchorHue.color(degrees: 120)
    let blue = AnchorHue.color(degrees: 240)
    #expect(red.r > red.g && red.r > red.b)
    #expect(yellow.r > yellow.b && yellow.g > yellow.b)
    #expect(blue.b > blue.r && blue.b > blue.g)
    // the module's own swatch color for the stored hue
    let stored = AnchorHue.stored(degrees: 200)
    let c = AnchorHue.color(degrees: 200), own = AnchorHue.color(stored: stored)
    #expect(c == own)
    #expect(AnchorHue.track.count == 361)
  }
}
