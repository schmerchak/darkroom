import Foundation
import Testing
@testable import DarktableKit

/// the Adjust panel as listed (.agents/design-adjust.md, A2): its
/// sub-groups, which open and close, and the rows they take
struct AdjustPanelTests {
  typealias A = Adjust

  // White Balance, then Light with Exposure and Contrast, and since A3
  // Highlights and Shadows after Contrast
  @Test func thePanelHasWhiteBalanceAndLight() {
    #expect(A.inPanel == [.whiteBalancePreset, .temperature, .tint, .exposure, .contrast, .highlights, .shadows])
    let listed = A.listed(visible: { _ in true }, open: { _ in true })
    #expect(listed.map(\.group) == [.whiteBalance, .light])
    #expect(listed.map(\.controls) == [[.whiteBalancePreset, .temperature, .tint],
                                       [.exposure, .contrast, .highlights, .shadows]])
  }

  // A3 measured contrastntexture's cost on the ARW at 900x600 (about 9 ms
  // added to a draft pass) under the user's 10 ms rule: it backs them
  @Test func highlightsAndShadowsAreContrastAndTexture() {
    #expect(A.highlightsShadows == .contrastntexture)
    #expect(A.backing(of: .shadows, toneMapper: .sigmoid)?.op == "contrastntexture")
    #expect(A.Control.highlights.undoName == "Highlights")
  }

  // a closed sub-group lists its header alone; one with nothing to show
  // is left out, header and all
  @Test func closedAndEmptySubGroups() {
    let listed = A.listed(visible: { $0.group != .light }, open: { $0 != .whiteBalance })
    #expect(listed.map(\.group) == [.whiteBalance])
    #expect(listed.first?.open == false)
    #expect(listed.map(\.rows) == [1])
    let open = A.listed(visible: { $0 != .tint }, open: { _ in true })
    #expect(open.map(\.rows) == [3, 5])
  }

  // the panel and each sub-group stay as the user left them, open at first
  @Test func openStateIsRememberedPerSubGroup() throws {
    let suite = "AdjustPanelTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(AdjustSection.load(nil, from: defaults))
    #expect(A.Group.allCases.allSatisfy { AdjustSection.load($0, from: defaults) })
    AdjustSection.save(.light, open: false, to: defaults)
    AdjustSection.save(nil, open: false, to: defaults)
    #expect(!AdjustSection.load(.light, from: defaults))
    #expect(!AdjustSection.load(nil, from: defaults))
    #expect(AdjustSection.load(.whiteBalance, from: defaults))
    let keys = [AdjustSection.key(nil)] + A.Group.allCases.map { AdjustSection.key($0) }
    #expect(Set(keys).count == keys.count)
    #expect(!keys.contains(GroupSection.key(.favorites)) && !keys.contains(GroupSection.key(.rest)))
  }

  // the channel names a control by its id or its label
  @Test func controlsAreFoundByName() {
    #expect(A.Control.named("contrast") == .contrast)
    #expect(A.Control.named("Exposure") == .exposure)
    #expect(A.Control.named("whiteBalancePreset") == .whiteBalancePreset)
    #expect(A.Control.named("nope") == nil)
  }
}

/// Adjust's rows show a number as the module's own row shows it: the
/// same units, so that the two read alike side by side
@Suite(.serialized) @MainActor
struct AdjustPanelEngineTests {
  @Test func numbersReadAsTheirModuleRows() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let modules = session.modules()
    for control in [Adjust.Control.exposure, .contrast, .highlights, .shadows] {
      let backing = try #require(Adjust.backing(of: control, toneMapper: nil))
      guard case .number(let name, let t, let unit) = backing.binding else {
        Issue.record("\(control) is no number"); continue
      }
      let m = try #require(modules.first { $0.op == backing.op && !$0.deprecated })
      let field = try #require(m.fields.first { $0.name == name })
      let values = Dictionary(m.fields.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a })
      let display = ParamRules.display(of: field, op: m.op, values: values)
      for stored in [-0.5, 0, 0.25, 1] {
        let row = display?.shown(stored) ?? stored
        #expect(abs(row - t.shown(stored, default: field.defaultValue)) < 1e-9, "\(control) at \(stored)")
      }
      #expect((display?.unit ?? "") == unit, "\(control)")
    }
  }
}
