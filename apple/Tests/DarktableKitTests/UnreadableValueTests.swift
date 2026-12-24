import CDTEngine
import Foundation
import Testing
@testable import DarktableKit

/// a parameter can hold NaN, an infinity or a value past its limits: an edit
/// written elsewhere, or a setting derived from others (F63 found a NaN
/// output_power). Int(_:) traps on those, so reading one must not crash
@Suite(.serialized) @MainActor
struct UnreadableValueTests {
  static let unreadable: [Double] = [.nan, .infinity, -.infinity, 1e300, -1e300]

  @Test func anIntegerSettingReadsAsInt() {
    #expect(3.0.integer() == 3)
    #expect(2.9.integer() == 2)
    #expect((-2.9).integer() == -2)
    #expect(4_294_967_295.0.integer(as: UInt32.self) == 4_294_967_295)
    for v in Self.unreadable { #expect(v.integer() == nil, "\(v)") }
    #expect((-1.0).integer(as: UInt32.self) == nil)
    #expect(4_294_967_296.0.integer(as: UInt32.self) == nil)
    #expect(3e9.integer(as: Int32.self) == nil)
  }

  @Test func everyModulesRulesReadUnreadableValues() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let modules = session.modules().filter { $0.instance == 0 }
    #expect(!modules.isEmpty)
    let channelmixer = try #require(modules.first { $0.op == "channelmixerrgb" })
    for v in Self.unreadable {
      for m in modules {
        let values = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, v) })
        let others: [String: [ParamRules.OtherModule]] = [
          "channelmixerrgb": [.init(enabled: true, values: Dictionary(uniqueKeysWithValues:
            channelmixer.fields.map { ($0.name, v) }))]]
        _ = ParamRules.fieldVisibility(of: m, values: values, image: [.raw, .bayer], others: others)
        for f in m.fields where f.kind == .choice {
          let choices = ParamRules.choices(of: f, in: m, values: values, image: [.raw, .bayer], others: others)
          // no choice is the current one: legacy choices stay out
          #expect(choices.allSatisfy { !$0.option.legacy }, "\(m.op).\(f.name) = \(v)")
        }
      }
    }
  }

  // darktable makes one of an old edit's white balance (temperature.c,
  // legacy_params()): the modules are listed all the same
  @Test func anEditWithAnUnreadableValueStillShowsItsModules() throws {
    let first = try #require(Fixture.engine.open(path: Fixture.raw)), photo = first.libraryID
    first.set(op: "temperature", field: "red", value: 2)
    #expect(first.save())
    // red 2, green 1, blue 1.5 and NaN
    #expect(dte_library_exec("""
      UPDATE main.history SET op_params = x'000000400000803F0000C03F0000C07F0000000000000000'
      WHERE imgid = \(photo) AND operation = 'temperature'
      """) == 0)
    let session = try #require(Fixture.engine.open(photo: photo))
    #expect(try #require(session.get(op: "temperature", field: "various")).isNaN)
    let module = try #require(session.modules().first { $0.op == "temperature" })
    #expect(module.fields.first { $0.name == "red" }?.value == 2)
    let various = try #require(module.fields.first { $0.name == "various" })
    #expect(various.value == various.defaultValue && various.value.isFinite)
  }

  @Test func colorCalibrationWithAnUnreadableIlluminantMatchesNone() {
    for v in Self.unreadable {
      let others: [String: [ParamRules.OtherModule]] = [
        "channelmixerrgb": [.init(enabled: true, values: ["illuminant": v, "adaptation": v])]]
      // not "same as pipeline" (0), so it adapts, as to an unknown illuminant
      #expect(ParamRules.colorCalibrationAdapts(image: [.raw], others: others))
      #expect(ParamRules.cameraPresetOffer(image: [.raw], others: others)
              == .unavailable(because: "Color calibration sets the white balance. Turn it off, or set its adaptation to none, to use a camera preset."))
    }
  }

  @Test func aCurveWithUnreadableCountsKeepsItsDefaults() {
    for v in Self.unreadable {
      let layout = CurveLayout.tonecurve
      let curve = layout.curve(0) { _ in v }
      #expect(curve.nodes.count == 2, "\(v)")
      #expect(curve.interpolation == .monotonic)
      #expect(layout.shownChannels(mode: v) == [0])
      _ = layout.changes(0, to: Curve(nodes: [.init(x: 0, y: 0), .init(x: 1, y: 1)], interpolation: .cubicSpline)) { _ in v }
    }
    // a finite count past the limits still clamps, as before
    #expect(CurveLayout.tonecurve.curve(0) { $0.hasPrefix("tonecurve_nodes") ? 99 : 0.5 }.nodes.count == Curve.maxNodes)
  }

  @Test func anUnreadableCropRatioIsFreehand() {
    for v in Self.unreadable {
      #expect(CropAspect.preset(d: v, n: v) == CropAspect.freehand, "\(v)")
      #expect(CropAspect.preset(d: v, n: 2) == CropAspect.freehand)
      #expect(CropAspect.ratio(d: v, n: 3, input: (3000, 2000)) == nil)
      #expect(CropAspect.ratio(d: 3, n: v, input: (3000, 2000)) == nil)
      #expect(!CropAspect.turns(d: v, n: v))
      _ = CropAspect.customName(d: v, n: v)
    }
  }

  @Test func anUnreadableOrientationIsTheDefaultAutodetect() {
    for v in Self.unreadable {
      #expect(Orientation.effective(stored: v, enabled: true, image: .clockwise) == .clockwise, "\(v)")
    }
  }

  @Test func anUnreadableFilmStockIsColor() {
    for v in Self.unreadable {
      #expect(Negadoctor.filmBase(["film_stock": v, "Dmin[0]": 1, "Dmin[1]": 0.5, "Dmin[2]": 0.25]) == [1, 0.5, 0.25])
    }
  }

  @Test func anUnreadableAnchorHueAppliesAsZero() {
    for v in Self.unreadable { #expect(AnchorHue.applied(stored: v) == 0, "\(v)") }
  }

  @Test func anUnreadableWhiteBalancePresetIsUnknown() {
    #expect(WhiteBalance.preset(nil) == WhiteBalance.Stored.asShot)
    #expect(WhiteBalance.preset(3) == WhiteBalance.Stored.daylight)
    for v in Self.unreadable { #expect(WhiteBalance.preset(v) == WhiteBalance.Stored.unknown, "\(v)") }
  }
}
