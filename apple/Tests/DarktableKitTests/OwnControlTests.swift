import Foundation
import Testing
@testable import DarktableKit

/// settings with a control of their own: overlay and watermark's nine
/// points, color harmonizer's hue
@Suite(.serialized) @MainActor
struct OwnControlTests {
  @MainActor static let modules: [ModuleInfo] = {
    let session = Fixture.engine.open(path: Fixture.raw)!
    return session.modules()
  }()

  private func field(_ op: String, _ name: String) throws -> (ModuleInfo, ParamField) {
    let m = try #require(Self.modules.first { $0.op == op })
    return (m, try #require(m.fields.first { $0.name == name }))
  }

  @Test func overlayAndWatermarkPlaceAtNinePoints() throws {
    for op in ["overlay", "watermark"] {
      let (_, alignment) = try field(op, "alignment")
      #expect(ParamRules.control(of: alignment, op: op) == .placement)
      // darktable's default: the center (overlay.c:90, watermark.c:99)
      #expect(Placement(stored: alignment.defaultValue) == Placement(row: .middle, column: .center))
    }
    #expect(Placement.allCases.map(\.stored) == (0...8).map(Double.init))
    for p in Placement.allCases { #expect(Placement(stored: p.stored) == p) }
    #expect(Placement(stored: 0) == Placement(row: .top, column: .left))
    #expect(Placement(stored: 5) == Placement(row: .middle, column: .right))
    #expect(Placement(stored: 6)?.name == "Bottom left")
    #expect(Placement(stored: 9) == nil && Placement(stored: -1) == nil)
    #expect(Set(Placement.allCases.map(\.symbol)).count == 9)
  }

  @Test func colorHarmonizersAnchorIsAHueControl() throws {
    let (_, anchor) = try field("colorharmonizer", "anchor_hue")
    #expect(ParamRules.control(of: anchor, op: "colorharmonizer") == .hue)
    #expect(ParamRules.display(of: anchor, op: "colorharmonizer", values: [:]) == nil)
  }
}
