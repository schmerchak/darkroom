import Foundation
import Testing
@testable import DarktableKit

/// View > Show Hidden Settings shows what the rules hide, with the reason;
/// settings without a control stay out
@Suite(.serialized) @MainActor
struct HiddenReasonTests {
  let session: EditSession
  let modules: [String: ModuleInfo]

  init() throws {
    session = try #require(Fixture.engine.open(path: Fixture.raw))
    modules = Dictionary(session.modules().filter { $0.instance == 0 }.map { ($0.op, $0) },
                         uniquingKeysWith: { a, _ in a })
  }

  func visibility(_ op: String, image: ImageTraits? = nil,
                  _ values: [String: Double] = [:]) throws -> [String: ParamRules.Visibility] {
    let m = try #require(modules[op])
    var all = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    all.merge(values) { _, new in new }
    let list = ParamRules.fieldVisibility(of: m, values: all, image: image ?? session.image)
    #expect(list.map(\.field.name) == m.fields.map(\.name))
    return Dictionary(uniqueKeysWithValues: list.map { ($0.field.name, $0.visibility) })
  }

  @Test func ruleHiddenSettingsSayWhy() throws {
    let cs = try visibility("demosaic", ["demosaicing_method": 0, "cs_enabled": 0])
    #expect(cs["cs_radius"] == .hidden(because: "Applies when capture sharpening is on."))
    #expect(cs["cs_enabled"] == .shown)
    #expect(try visibility("rawprepare")["flat_field"] == .hidden(because: "Needs a DNG with a gain map."))
    #expect(try visibility("exposure", ["mode": 0])["deflicker_percentile"]
            == .hidden(because: "Applies in automatic mode."))
    #expect(try visibility("channelmixerrgb", ["adaptation": 4])["illuminant"]
            == .hidden(because: "Doesn't apply while adaptation is none."))
  }

  // darktable labels the switch "enabled" under a "capture sharpen
  // controls" heading the inspector has no place for
  @Test func captureSharpeningsSwitchIsNamedAndLeadsWhatItReveals() throws {
    let m = try #require(modules["demosaic"])
    let enabled = try #require(m.fields.first { $0.name == "cs_enabled" })
    #expect(ParamRules.label(of: enabled, op: "demosaic") == "Capture sharpening")
    let radius = try #require(m.fields.first { $0.name == "cs_radius" })
    #expect(ParamRules.label(of: radius, op: "demosaic") == "Radius")
    let order = ParamRules.ordered(m.fields, op: "demosaic", name: \.name).map(\.name)
    let at = try #require(order.firstIndex(of: "cs_enabled"))
    #expect(order[at + 1] == "cs_radius")
    #expect(order.filter { $0 != "cs_enabled" } == m.fields.map(\.name).filter { $0 != "cs_enabled" })
  }

  @Test func theFirstUnmetConditionIsTheReason() throws {
    // not a Bayer sensor: the method does not matter
    #expect(try visibility("demosaic", image: [.raw, .xtrans], ["demosaicing_method": 0])["median_thrs"]
            == .hidden(because: "Needs a Bayer sensor."))
    #expect(try visibility("demosaic", ["demosaicing_method": 5])["median_thrs"]
            == .hidden(because: "Applies with the PPG method."))
    let off = try visibility("demosaic", ["demosaicing_method": 0, "cs_enabled": 0, "cs_boost": 0])
    #expect(off["cs_center"] == .hidden(because: "Applies when capture sharpening is on."))
    let noBoost = try visibility("demosaic", ["demosaicing_method": 0, "cs_enabled": 1, "cs_boost": 0])
    #expect(noBoost["cs_center"] == .hidden(because: "Applies when corner boost is on."))
  }

  @Test func settingsWithoutAControlStayOut() throws {
    #expect(try visibility("ashift")["orthocorr"] == .never)
    #expect(try visibility("lens")["crop"] == .never)
    #expect(try visibility("channelmixerrgb")["normalize_R"] == .never)
    // a menu of legacy values only
    #expect(try visibility("colorin")["type"] == .never)
  }

  @Test func whiteBalanceSaysColorCalibrationSetsIt() throws {
    let wb = try #require(modules["temperature"])
    let adapting = ParamRules.OtherModule(enabled: true, values: ["illuminant": 10, "adaptation": 1])
    #expect(ParamRules.note(of: wb, image: [.raw, .bayer], others: ["channelmixerrgb": [adapting]])
            == "Color calibration sets the white balance.")
    // the color calibration checkbox, in camera reference
    let values = Dictionary(uniqueKeysWithValues: wb.fields.map { ($0.name, $0.value) })
      .merging(["preset": 3]) { $1 }
    #expect(ParamRules.fieldVisibility(of: wb, values: values, image: [.raw, .bayer])
      .first { $0.field.name == "late_correction" }?.visibility == .hidden(because: "Doesn't apply to the camera reference."))
  }

  /// every reason, over each module's settings switched through their
  /// values, one at a time, on a few kinds of image
  @Test func everyReasonIsASentence() throws {
    var reasons: Set<String> = []
    let images: [ImageTraits] = [session.image, [.raw, .xtrans], [.raw, .bayer4], [], [.raw, .sraw, .monochrome]]
    for m in modules.values where ParamRules.rules[m.op] != nil {
      let base = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
      var variants = [base]
      for f in m.fields {
        let values: [Double] = switch f.kind {
        case .choice: f.options.map { Double($0.value) }
        case .toggle: [0, 1]
        case .float, .int: [f.min ?? 0, 0, 1, f.max ?? 1, -100]
        }
        variants += values.map { base.merging([f.name: $0]) { _, new in new } }
      }
      for image in images {
        for values in variants {
          for (_, v) in ParamRules.fieldVisibility(of: m, values: values, image: image) {
            if case .hidden(let why) = v { reasons.insert(why) }
          }
        }
      }
    }
    #expect(reasons.count > 30)
    for why in reasons {
      #expect(why.first?.isUppercase == true && why.hasSuffix("."), "\(why)")
      #expect(!why.contains("_"), "\(why)")
    }
  }
}
