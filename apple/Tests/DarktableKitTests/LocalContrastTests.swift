import Foundation
import Testing
@testable import DarktableKit

/// local contrast's two filters read sigma_r and sigma_s as different
/// settings: highlights and shadows for the local laplacian, contrast and
/// coarseness for the bilateral grid (bilat.c gui_init, 429-480). a mode
/// switch puts in values that mean something in the new mode, as
/// darktable's gui_changed does (bilat.c:380-391)
struct LocalContrastTests {
  let laplacian = 1.0, bilateral = 0.0

  @Test func eachModeNamesAndRangesItsSlidersAsDarktableDoes() throws {
    let highlights = try #require(LocalContrast.display(of: "sigma_r", mode: laplacian))
    #expect(highlights.label == "Highlights")
    #expect(highlights.range == 0...2)
    #expect(highlights.unit == "%" && highlights.shown(0.5) == 50 && highlights.fractionLength == 0)
    #expect(highlights.defaultValue == 0.5)
    let shadows = try #require(LocalContrast.display(of: "sigma_s", mode: laplacian))
    #expect(shadows.label == "Shadows" && shadows.range == 0...2 && shadows.unit == "%")

    let contrast = try #require(LocalContrast.display(of: "sigma_r", mode: bilateral))
    #expect(contrast.label == "Contrast")
    #expect(contrast.range == 1...100 && contrast.defaultValue == 20)
    #expect(contrast.unit.isEmpty && contrast.shown(20) == 20 && contrast.fractionLength == 0)
    let coarseness = try #require(LocalContrast.display(of: "sigma_s", mode: bilateral))
    #expect(coarseness.label == "Coarseness" && coarseness.range == 3...100 && coarseness.defaultValue == 50)

    // detail is a percentage from 0 for -1, the same in both modes
    for mode in [laplacian, bilateral] {
      let detail = try #require(LocalContrast.display(of: "detail", mode: mode))
      #expect(detail.label == "Detail" && detail.unit == "%")
      #expect(detail.shown(0.25) == 125 && detail.stored(150) == 0.5)
      #expect(detail.range == -1...4)
    }
    let midtone = try #require(LocalContrast.display(of: "midtone", mode: laplacian))
    #expect(midtone.label == "Midtone range" && midtone.fractionLength == 3)
    #expect(LocalContrast.display(of: "mode", mode: laplacian) == nil)
  }

  @Test func aFirstSwitchStartsTheNewModeAtItsDefaults() {
    var memory = LocalContrast.Memory()
    // what gui_update leaves in the other mode's sliders (bilat.c:409-420)
    let toBilateral = LocalContrast.switching(
      to: bilateral, from: ["mode": laplacian, "sigma_r": 0.7, "sigma_s": 0.8, "detail": 0.4], memory: &memory)
    #expect(toBilateral == ["mode": bilateral, "sigma_r": 20, "sigma_s": 50])

    var fresh = LocalContrast.Memory()
    let toLaplacian = LocalContrast.switching(
      to: laplacian, from: ["mode": bilateral, "sigma_r": 30, "sigma_s": 60], memory: &fresh)
    #expect(toLaplacian == ["mode": laplacian, "sigma_r": 0.5, "sigma_s": 0.5])
  }

  @Test func switchingBackBringsBackTheModesOwnValues() {
    var memory = LocalContrast.Memory()
    var values: [String: Double] = ["mode": laplacian, "sigma_r": 0.7, "sigma_s": 0.8, "detail": 0.4, "midtone": 0.3]
    values.merge(LocalContrast.switching(to: bilateral, from: values, memory: &memory)) { $1 }
    // edited in the bilateral grid
    values["sigma_r"] = 35
    values.merge(LocalContrast.switching(to: laplacian, from: values, memory: &memory)) { $1 }
    #expect(values == ["mode": laplacian, "sigma_r": 0.7, "sigma_s": 0.8, "detail": 0.4, "midtone": 0.3])
    values.merge(LocalContrast.switching(to: bilateral, from: values, memory: &memory)) { $1 }
    #expect(values["sigma_r"] == 35 && values["sigma_s"] == 50)
    // detail and midtone range are the same settings in both modes
    #expect(values["detail"] == 0.4 && values["midtone"] == 0.3)
  }

  @Test func pickingTheCurrentModeChangesNothing() {
    var memory = LocalContrast.Memory()
    #expect(LocalContrast.switching(to: laplacian, from: ["mode": laplacian, "sigma_r": 0.7], memory: &memory).isEmpty)
  }

}

/// the switch as the app makes it: one batch, one step of undo
@Suite(.serialized) @MainActor
struct LocalContrastUndoTests {
  @Test func searchFindsTheSettingByTheNameItHasInTheMode() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let bilat = try #require(session.modules().first { $0.op == "bilat" })
    let field = try #require(bilat.fields.first { $0.name == "sigma_r" })
    #expect(ParamRules.label(of: field, op: "bilat", values: ["mode": 0]) == "Contrast")
    #expect(ParamRules.label(of: field, op: "bilat", values: ["mode": 1]) == "Highlights")
    #expect(ParamRules.display(of: field, op: "bilat", values: ["mode": 0])?.label == "Contrast")
    let ev = try #require(session.modules().first { $0.op == "exposure" }?.fields.first { $0.name == "exposure" })
    // other modules keep their names; exposure gains its unit (FieldUnits)
    #expect(ParamRules.display(of: ev, op: "exposure", values: [:])?.label == "Exposure")
    // darktable puts detail right under the mode (bilat.c gui_init)
    let order = ParamRules.ordered(bilat.fields, op: "bilat", name: \.name).map(\.name)
    #expect(order.prefix(2) == ["mode", "detail"])
  }

  @Test func aModeSwitchIsOneStepThatUndoes() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 400, height: 300)
    #expect(session.setEnabled(op: "bilat", true))
    #expect(session.set(op: "bilat", field: "detail", value: 1.0))
    let laplacianFrame = try #require(session.render())
    let before = ["mode", "sigma_r", "sigma_s"].map { session.get(op: "bilat", field: $0) }
    #expect(before == [1, 0.5, 0.5])

    let m = UndoManager()
    m.groupsByEvent = false
    var shown: [String: Double] = ["mode": 1, "sigma_r": 0.5, "sigma_s": 0.5]
    let undo = EditUndo(session: session, capture: { shown }, apply: { shown = $0 })
    undo.undoManager = m
    var memory = LocalContrast.Memory()
    let values = LocalContrast.switching(to: 0, from: shown, memory: &memory)
    undo.edit("Local Contrast Mode") {
      for (name, value) in values { _ = session.set(op: "bilat", field: name, value: value) }
      shown.merge(values) { $1 }
      return true
    }
    #expect(m.undoActionName == "Local Contrast Mode")
    let bilateralFrame = try #require(session.render())
    #expect(["mode", "sigma_r", "sigma_s"].map { session.get(op: "bilat", field: $0) } == [0, 20, 50])
    #expect(abs(meanLevel(bilateralFrame) - meanLevel(laplacianFrame)) > 1e-4)

    m.undo()
    let undone = try #require(session.render())
    #expect(["mode", "sigma_r", "sigma_s"].map { session.get(op: "bilat", field: $0) } == before)
    #expect(shown == ["mode": 1, "sigma_r": 0.5, "sigma_s": 0.5])
    #expect(abs(meanLevel(undone) - meanLevel(laplacianFrame)) < 1e-4)
    #expect(!m.canUndo)

    m.redo()
    _ = try #require(session.render())
    #expect(["mode", "sigma_r", "sigma_s"].map { session.get(op: "bilat", field: $0) } == [0, 20, 50])
  }
}
