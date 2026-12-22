import Foundation
import Testing
@testable import DarktableKit

/// sliders span an everyday stretch; typing goes beyond it, up to the
/// parameter's limits, and the slider stretches to show the value
@Suite(.serialized) @MainActor
struct SliderRangeTests {
  private static var modules: [ModuleInfo] { FieldUnitsTests.modules }

  private func field(_ op: String, _ name: String) throws -> ParamField {
    let m = try #require(Self.modules.first { $0.op == op })
    return try #require(m.fields.first { $0.name == name })
  }

  @Test func exposureSpansFiveEVEitherWay() throws {
    let exposure = try field("exposure", "exposure")
    let range = try #require(ParamRules.sliderRange(of: exposure, op: "exposure", values: [:]))
    #expect(range.everyday == -5...5)
    #expect(range.limits == -18...18)
    // the default, 0.7 EV, sits inside
    #expect(range.span(showing: exposure.defaultValue) == -5...5)
  }

  @Test func deflickerTargetsUpToTenEVBelowWhite() throws {
    let target = try field("exposure", "deflicker_target_level")
    let range = try #require(ParamRules.sliderRange(of: target, op: "exposure", values: [:]))
    #expect(range.everyday == -10...0)
    #expect(range.limits == -18...18)
    // the default, -4 EV, sits inside
    #expect(range.span(showing: target.defaultValue) == -10...0)
  }

  @Test func typedBeyondTheSliderIsKeptAndShown() throws {
    let exposure = try field("exposure", "exposure")
    let display = ParamRules.display(of: exposure, op: "exposure", values: [:])
    let range = try #require(ParamRules.sliderRange(of: exposure, op: "exposure", values: [:]))
    let format = ValueFormat(fractionLength: 3, locale: Locale(identifier: "en_US"))
    #expect(range.typed("7", display: display, format: format) == 7)
    #expect(range.typed("-7.25", display: display, format: format) == -7.25)
    #expect(range.span(showing: 7) == -5...7)
    #expect(range.span(showing: -7.25) == -7.25...5)
    // held to the parameter's limits
    #expect(range.typed("30", display: display, format: format) == 18)
    #expect(range.span(showing: 30) == -5...18)
    #expect(range.typed("seven", display: display, format: format) == nil)
    // back inside, the slider is the everyday one again
    #expect(range.span(showing: exposure.defaultValue) == range.everyday)
  }

  /// a field reads its own unit, and refuses a typo whole
  @Test func typedWithTheFieldsUnit() throws {
    let exposure = try field("exposure", "exposure")
    let display = ParamRules.display(of: exposure, op: "exposure", values: [:])
    let range = try #require(ParamRules.sliderRange(of: exposure, op: "exposure", values: [:]))
    let shown = ValueFormat.of(exposure, display: display)
    let format = ValueFormat(fractionLength: shown.fractionLength, unit: shown.unit, locale: Locale(identifier: "en_US"))
    #expect(format.unit == " EV")
    #expect(range.typed("0.7 EV", display: display, format: format) == 0.7)
    #expect(range.typed("+1", display: display, format: format) == 1)
    #expect(range.typed("0.71.5", display: display, format: format) == nil)
    #expect(range.typed("35%", display: display, format: format) == nil)
  }

  /// typed in the units shown: a percentage is stored as a fraction
  @Test func typedInShownUnits() throws {
    let purity = try field("primaries", "red_purity")
    let display = try #require(ParamRules.display(of: purity, op: "primaries", values: [:]))
    let range = try #require(ParamRules.sliderRange(of: purity, op: "primaries", values: [:]))
    #expect(range.everyday == 0.5...1.5)
    let format = ValueFormat(fractionLength: display.fractionLength, locale: Locale(identifier: "en_US"))
    // purity shows as % offset by -100 (primaries.c:370-374)
    let stored = try #require(range.typed("150", display: display, format: format))
    #expect(abs(stored - 2.5) < 1e-12)
    #expect(range.span(showing: stored).upperBound == stored)
  }

  /// every value typed, the slider's ends included, is stored so that it
  /// shows again as typed, and a slider is never narrower than the
  /// everyday stretch
  @Test func roundTripsAcrossTheLimits() throws {
    var checked = 0
    for m in Self.modules {
      for f in m.fields where f.kind == .float || f.kind == .int {
        guard m.op != LocalContrast.op,
              let range = ParamRules.sliderRange(of: f, op: m.op, values: [:]) else { continue }
        let display = ParamRules.display(of: f, op: m.op, values: [:])
        let format = ValueFormat(fractionLength: display?.fractionLength ?? (f.kind == .int ? 0 : 2),
                                 locale: Locale(identifier: "en_US"))
        for v in [range.limits.lowerBound, range.everyday.lowerBound, range.everyday.upperBound, range.limits.upperBound] {
          let shown = display?.shown(v) ?? v
          let text = format.format(shown)
          let stored = try #require(range.typed(text, display: display, format: format))
          #expect(range.limits.contains(stored), "\(m.op).\(f.name): \(text) set \(stored)")
          let back = Double(Float(stored))
          #expect(format.format(display?.shown(back) ?? back) == text, "\(m.op).\(f.name): \(text)")
          #expect(range.span(showing: stored).lowerBound <= range.everyday.lowerBound)
          #expect(range.span(showing: stored).upperBound >= range.everyday.upperBound)
          checked += 1
        }
      }
    }
    #expect(checked > 1000)
  }

  /// the table names settings the engine has, within their limits
  @Test func everyEntryFitsItsSetting() throws {
    let ops = Set(Self.modules.map(\.op))
    for (key, everyday) in SliderRange.table {
      let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
      guard ops.contains(parts[0]) else { continue }
      let f = try field(parts[0], parts[1])
      let lo = try #require(f.min), hi = try #require(f.max)
      // the limits are floats: 0.1 is 0.10000000149
      #expect(lo - 1e-6 <= everyday.lowerBound && everyday.upperBound <= hi + 1e-6, "\(key): \(everyday) outside \(lo)...\(hi)")
      #expect(everyday.lowerBound < everyday.upperBound)
    }
  }

  @Test func clampsTheEverydayStretchIntoTheLimits() {
    let r = SliderRange(everyday: -5...5, limits: 0...1)
    #expect(r.everyday == 0...1)
    let inside = SliderRange(everyday: 2...3, limits: 0...10)
    #expect(inside.span(showing: 9) == 2...9)
    #expect(inside.span(showing: 0.5) == 0.5...3)
  }
}
