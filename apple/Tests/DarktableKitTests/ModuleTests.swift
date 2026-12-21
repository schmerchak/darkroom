import Foundation
import Testing
@testable import DarktableKit

@Suite(.serialized) @MainActor
struct ModuleTests {
  func session() throws -> EditSession {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 400, height: 300)
    return s
  }

  @Test func modulesComeInPipelineOrder() throws {
    let modules = try session().modules()
    let ops = modules.map(\.op)
    let raw = try #require(ops.firstIndex(of: "rawprepare"))
    let exposure = try #require(ops.firstIndex(of: "exposure"))
    let colorout = try #require(ops.firstIndex(of: "colorout"))
    #expect(raw < exposure && exposure < colorout)
    // one entry per module instance
    #expect(Set(ops).count == ops.count)
  }

  @Test func exposureDescribesItsParameters() throws {
    let exposure = try #require(try session().modules().first { $0.op == "exposure" })
    #expect(exposure.name == "exposure")
    #expect(exposure.enabled)
    #expect(!exposure.hidden)

    let ev = try #require(exposure.fields.first { $0.name == "exposure" })
    #expect(ev.kind == .float && ev.min == -18 && ev.max == 18)
    // the default this image gets, as darktable's reset restores it, not
    // the parameter's: exposure starts raws at +0.7 EV (exposure.c)
    #expect(abs(ev.defaultValue - 0.7) < 1e-6)
    // no $DESCRIPTION: the label is the field name
    #expect(ev.label == "exposure")

    let black = try #require(exposure.fields.first { $0.name == "black" })
    #expect(black.label == "black level correction")

    let mode = try #require(exposure.fields.first { $0.name == "mode" })
    #expect(mode.kind == .choice)
    #expect(mode.options.map(\.label) == ["manual", "automatic"])
    #expect(mode.options.map(\.value) == [0, 1])

    let bias = try #require(exposure.fields.first { $0.name == "compensate_exposure_bias" })
    #expect(bias.kind == .toggle && bias.defaultValue == 1)
  }

  @Test func currentValuesComeWithTheSchema() throws {
    let s = try session()
    let start = try #require(s.get(op: "exposure", field: "exposure"))
    let ev = try #require(s.modules().first { $0.op == "exposure" }?.fields.first { $0.name == "exposure" })
    #expect(ev.value == start)
  }

  @Test func typedValuesRoundTrip() throws {
    let s = try session()
    #expect(s.set(op: "exposure", field: "mode", value: 1))
    #expect(s.get(op: "exposure", field: "mode") == 1)
    #expect(s.set(op: "exposure", field: "compensate_exposure_bias", value: 1))
    #expect(s.get(op: "exposure", field: "compensate_exposure_bias") == 1)
    // the queued value is what the schema reports until it is rendered
    _ = s.render()
    let fields = try #require(s.modules().first { $0.op == "exposure" }?.fields)
    #expect(fields.first { $0.name == "mode" }?.value == 1)
  }

  @Test func disablingAModuleChangesTheRender() throws {
    let s = try session()
    let before = try #require(s.render())
    #expect(s.isEnabled(op: "exposure") == true)
    let generation = s.generation
    #expect(s.setEnabled(op: "exposure", false))
    #expect(s.generation > generation)
    #expect(s.isEnabled(op: "exposure") == false)
    let after = try #require(s.render())
    #expect(s.modules().first { $0.op == "exposure" }?.enabled == false)
    // the raw's default exposure is positive, so the image gets darker
    #expect(meanLevel(after) < meanLevel(before) * 0.95)
  }

  @Test func unknownModulesAndFieldsAreRejected() throws {
    let s = try session()
    #expect(!s.set(op: "nonexistent", field: "x", value: 1))
    #expect(!s.set(op: "exposure", field: "nonexistent", value: 1))
    #expect(!s.setEnabled(op: "nonexistent", true))
    #expect(s.get(op: "exposure", field: "nonexistent") == nil)
    #expect(s.isEnabled(op: "nonexistent") == nil)
  }
}

@Suite(.serialized) @MainActor
struct VisibilityTests {
  let session: EditSession
  let modules: [String: ModuleInfo]

  init() throws {
    session = try #require(Fixture.engine.open(path: Fixture.raw))
    modules = Dictionary(session.modules().filter { $0.instance == 0 }.map { ($0.op, $0) },
                         uniquingKeysWith: { a, _ in a })
  }

  func shown(_ op: String, _ values: [String: Double] = [:]) throws -> [String] {
    let m = try #require(modules[op])
    var all = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    all.merge(values) { _, new in new }
    return ParamRules.visibleFields(of: m, values: all, image: session.image).map(\.name)
  }

  @Test func theFixtureIsABayerRaw() {
    #expect(session.image.contains(.raw))
    #expect(session.image.contains(.bayer))
    #expect(!session.image.contains(.xtrans))
    #expect(!session.image.contains(.monochrome))
  }

  @Test func undescribedChoicesAreLegacy() throws {
    let illuminant = try #require(modules["channelmixerrgb"]?.fields.first { $0.name == "illuminant" })
    #expect(illuminant.options.first { $0.value == 2 }?.legacy == false)
    // detect from surfaces: hidden in darktable's menu, kept for old edits
    #expect(illuminant.options.first { $0.value == 8 }?.legacy == true)
  }

  @Test func exposureShowsTheSettingsOfItsMode() throws {
    let manual = try shown("exposure", ["mode": 0])
    #expect(manual.contains("exposure") && !manual.contains("deflicker_percentile"))
    let automatic = try shown("exposure", ["mode": 1])
    #expect(automatic.contains("deflicker_percentile") && automatic.contains("deflicker_target_level"))
    #expect(!automatic.contains("exposure"))
    #expect(manual.contains("black") && automatic.contains("black"))
  }

  @Test func highlightsShowsTheSettingsOfItsMethod() throws {
    let opposed = try shown("highlights", ["mode": 5])
    #expect(opposed.contains("clip") && !opposed.contains("iterations") && !opposed.contains("recovery"))
    let laplacian = try shown("highlights", ["mode": 3])
    #expect(laplacian.contains("iterations") && laplacian.contains("noise_level"))
    let segments = try shown("highlights", ["mode": 4, "recovery": 0])
    #expect(segments.contains("recovery") && !segments.contains("strength"))
    #expect(try shown("highlights", ["mode": 4, "recovery": 5]).contains("strength"))
  }

  @Test func settingsDarktableNeverShowsAreHidden() throws {
    // a profile menu of C names: darktable builds its own control for it
    #expect(!(try shown("colorin")).contains("type"))
    #expect(!(try shown("colorout")).contains("intent"))
    #expect(!(try shown("channelmixerrgb")).contains("normalize_R"))
    #expect(!(try shown("temperature")).contains("preset"))
  }

  @Test func demosaicOffersTheMethodsOfTheSensor() throws {
    let m = try #require(modules["demosaic"])
    let method = try #require(m.fields.first { $0.name == "demosaicing_method" })
    let values = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    let offered = ParamRules.options(of: method, in: m, values: values, image: session.image).map(\.value)
    #expect(offered.contains(5) && offered.contains(1))  // RCD, AMaZE
    #expect(!offered.contains(1025))                      // Markesteijn: X-Trans only
    #expect(try shown("demosaic", ["demosaicing_method": 6]).contains("lmmse_refine"))
    #expect(!(try shown("demosaic", ["demosaicing_method": 5])).contains("lmmse_refine"))
  }

  @Test func colorCalibrationShowsTheIlluminantsSettings() throws {
    #expect(try shown("channelmixerrgb", ["illuminant": 4]).contains("illum_fluo"))
    #expect(!(try shown("channelmixerrgb", ["illuminant": 11])).contains("illum_fluo"))
    #expect(try shown("channelmixerrgb", ["illuminant": 2]).contains("temperature"))
    #expect(try shown("channelmixerrgb", ["illuminant": 7]).contains("x"))
    let bypass = try shown("channelmixerrgb", ["adaptation": 4, "illuminant": 2])
    #expect(!bypass.contains("illuminant") && !bypass.contains("temperature"))
  }

  @Test func sigmoidShowsPrimariesForPerChannelOnly() throws {
    #expect(try shown("sigmoid", ["color_processing": 0]).contains("red_inset"))
    let ratio = try shown("sigmoid", ["color_processing": 1])
    #expect(!ratio.contains("red_inset") && !ratio.contains("hue_preservation"))
  }
}
