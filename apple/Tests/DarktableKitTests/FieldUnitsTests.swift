import Foundation
import Testing
@testable import DarktableKit

/// settings shown in darktable's units: EV, percentages, degrees. the
/// stored value stays what was set: a typed number comes back as typed, and
/// what is shown and left alone writes nothing (ValueFormat.edited)
@Suite(.serialized) @MainActor
struct FieldUnitsTests {
  @MainActor static let modules: [ModuleInfo] = {
    let session = Fixture.engine.open(path: Fixture.raw)!
    return session.modules()
  }()

  private func field(_ op: String, _ name: String) throws -> (ModuleInfo, ParamField) {
    let m = try #require(Self.modules.first { $0.op == op })
    return (m, try #require(m.fields.first { $0.name == name }))
  }

  @Test func showsSettingsAsDarktableDoes() throws {
    let (_, exposure) = try field("exposure", "exposure")
    let ev = try #require(ParamRules.display(of: exposure, op: "exposure", values: [:]))
    #expect(ev.unit == " EV" && ev.fractionLength == 3 && ev.shown(0.7) == 0.7)
    #expect(ev.label == "Exposure")

    // a fraction up to 1 is a percentage: times 100, no decimals
    let (_, opacity) = try field("watermark", "opacity")
    #expect(opacity.max! > 10)
    let (_, hue) = try field("sigmoid", "hue_preservation")
    let percent = try #require(ParamRules.display(of: hue, op: "sigmoid", values: [:]))
    #expect(percent.unit == "%")

    // radians as degrees
    let (_, rotation) = try field("primaries", "red_hue")
    let degrees = try #require(ParamRules.display(of: rotation, op: "primaries", values: [:]))
    #expect(degrees.unit == "°" && abs(degrees.shown(Double.pi / 2) - 90) < 1e-9 && degrees.fractionLength == 1)

    // shown the other way around: the right margin of crop
    let (_, cw) = try field("crop", "cw")
    let margin = try #require(ParamRules.display(of: cw, op: "crop", values: [:]))
    #expect(margin.shown(1) == 0 && margin.shown(0.9) == 10 && margin.scale < 0)
  }

  // scans of negatives, as negadoctor.c gui_init sets its sliders up. the
  // film base is an array of one element per channel
  @Test func negadoctorsSettingsAreInItsUnits() throws {
    let m = try #require(Self.modules.first { $0.op == "negadoctor" })
    func shown(_ name: String, _ value: Double) throws -> String {
      let field = try #require((m.fields + m.arrayFields).first { $0.name == name })
      let d = try #require(ParamRules.display(of: field, op: "negadoctor", values: [:]))
      let format = ValueFormat(fractionLength: d.fractionLength, unit: d.unit, locale: Locale(identifier: "en_US"))
      // typed as it is shown, it is the same setting
      let range = try #require(ParamRules.sliderRange(of: field, op: "negadoctor", values: [:]))
      let text = format.format(d.shown(value)) + d.unit
      #expect(try abs(#require(range.typed(text, display: d, format: format)) - value) < 1e-9)
      return text
    }
    #expect(try shown("black", 0.0755) == "7.55%")
    #expect(try shown("soft_clip", 0.75) == "75.00%")
    #expect(try shown("D_max", 2.05) == "2.05 dB")
    #expect(try shown("offset", -0.05) == "-0.05 dB")
    #expect(try ["Dmin[0]", "Dmin[1]", "Dmin[2]"].map { try shown($0, 0.45) } == ["45.00%", "45.00%", "45.00%"])
  }

  // AgX's pivot is stored as a fraction of the module's own range from black
  // to white, and shown in EV (agx.c, _update_pivot_slider_settings)
  @Test func agxsPivotIsInTheRangeItLiesIn() throws {
    let (m, pivot) = try field("agx", "curve_pivot_x")
    var values = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.defaultValue) })
    values["range_black_relative_ev"] = -10
    values["range_white_relative_ev"] = 6.5
    let d = try #require(ParamRules.display(of: pivot, op: "agx", values: values))
    let format = ValueFormat.of(pivot, display: d)
    let range = try #require(ParamRules.sliderRange(of: pivot, op: "agx", values: values))
    #expect(format.format(d.shown(pivot.defaultValue)) == format.format(0))
    #expect(d.shown(0) == -10 && d.shown(1) == 6.5 && d.unit == " EV" && d.fractionLength == 2)
    let typed = try #require(range.typed("0", display: d, format: format))
    #expect(abs(typed - 10 / 16.5) < 1e-9)
    #expect(range.typed("-20", display: d, format: format) == 0 && range.limits == 0...1)
    // another range: the same EV is elsewhere, the default with it
    values["range_black_relative_ev"] = -5
    values["range_white_relative_ev"] = 5
    let other = try #require(ParamRules.display(of: pivot, op: "agx", values: values))
    #expect(other.stored(1) == 0.6 && other.defaultValue == 0.5)
    // no range, no EV
    values["range_white_relative_ev"] = .nan
    #expect(ParamRules.display(of: pivot, op: "agx", values: values) == nil)
  }

  @Test func bauhausRulesForPercentages() {
    // a range up to 10 is a fraction; above, already in percent
    let fraction = FieldUnits.emulate([.format("%")], min: 0, max: 1, integer: false)
    #expect(fraction.factor == 100 && fraction.digits == 0)
    let percent = FieldUnits.emulate([.format("%")], min: 0, max: 100, integer: false)
    #expect(percent.factor == 1 && percent.digits == 2)
    // a factor set first stays
    let set = FieldUnits.emulate([.factor(50), .format("%")], min: 0, max: 1, integer: false)
    #expect(set.factor == 50)
    // digits set after the format win
    let digits = FieldUnits.emulate([.format("%"), .digits(1)], min: 0, max: 1, integer: false)
    #expect(digits.digits == 1)
    #expect(FieldUnits.emulate([.format(" px")], min: 0, max: 1000, integer: true).digits == 0)
  }

  @Test func aDegenerateRangeGetsTheLeastDigits() {
    // log10 of nothing: darktable's floor of 2 digits, without trapping
    #expect(FieldUnits.emulate([], min: 0, max: 0, integer: false).digits == 2)
    #expect(FieldUnits.emulate([], min: 5, max: 5, integer: false).digits == 2)
    #expect(FieldUnits.emulate([], min: 1, max: 0, integer: false).digits == 2)
    #expect(FieldUnits.emulate([], min: .nan, max: 1, integer: false).digits == 2)
    #expect(FieldUnits.emulate([], min: -.infinity, max: .infinity, integer: false).digits == 2)
    #expect(FieldUnits.emulate([], min: 0, max: .greatestFiniteMagnitude, integer: false).digits == 2)
    // a range past what a float holds still gets a finite count
    #expect(FieldUnits.emulate([], min: 0, max: 1e-300, integer: false).digits < 400)
  }

  @Test func everyEntryNamesASettingTheEngineHas() {
    let ops = Set(Self.modules.map(\.op))
    for key in FieldUnits.table.keys {
      let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
      // modules this build leaves out are not listed
      guard ops.contains(parts[0]) else { continue }
      let m = Self.modules.first { $0.op == parts[0] }!
      #expect((m.fields + m.arrayFields).contains { $0.name == parts[1] }, "\(key) is not a setting")
    }
  }

  /// every value a user can type, at the precision shown, is stored so that
  /// it shows again as typed, through the float the param is
  @Test func typedValuesComeBackAsTyped() throws {
    var checked = 0
    for m in Self.modules {
      for f in m.fields + m.arrayFields {
        guard let display = ParamRules.display(of: f, op: m.op, values: [:]), m.op != LocalContrast.op else { continue }
        let format = ValueFormat(fractionLength: display.fractionLength, locale: Locale(identifier: "en_US"))
        let lo = display.shown(display.range.lowerBound), hi = display.shown(display.range.upperBound)
        let step = pow(10, -Double(display.fractionLength))
        let count = Int(((max(lo, hi) - min(lo, hi)) / step).rounded(.down))
        // the ends, and up to 400 values between
        let stride = max(1, count / 400)
        for k in Swift.stride(from: 0, through: count, by: stride) {
          let typed = (min(lo, hi) + Double(k) * step)
          let text = format.format(typed)
          let parsed = try #require(try? format.parseStrategy.parse(text))
          let stored = Double(Float(display.stored(parsed)))
          #expect(format.format(display.shown(stored)) == text, "\(m.op).\(f.name): \(text) shows as \(format.format(display.shown(stored)))")
          checked += 1
        }
        // the default, shown and left alone, writes nothing
        let shown = format.format(display.shown(f.defaultValue))
        #expect(try format.edited(shown, from: display.shown(f.defaultValue)) == nil)
      }
    }
    #expect(checked > 1000)
  }
}
