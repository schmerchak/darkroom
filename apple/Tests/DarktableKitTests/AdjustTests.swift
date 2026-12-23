import Foundation
import Testing
@testable import DarktableKit

/// the Adjust panel's model (.agents/design-adjust.md, A1): which module
/// setting each control is, in what units, and when it is shown
struct AdjustTests {
  typealias A = Adjust

  /// a field as the engine describes it: (name, min, max, default, value)
  typealias Spec = (name: String, min: Double, max: Double, default: Double, value: Double)

  /// a module as the engine lists it, decoded the same way
  static func module(_ op: String, instance: Int = 0, multiName: String? = nil, enabled: Bool = false,
                     deprecated: Bool = false, _ fields: [Spec] = []) -> ModuleInfo {
    let json: [String: Any] = [
      "op": op, "instance": instance, "name": op, "multi_name": multiName ?? "",
      "multi_name_hand_edited": multiName != nil,
      "iop_order": 0, "can_new_instance": true, "can_move_earlier": true, "can_move_later": true,
      "enabled": enabled, "can_disable": true, "hidden": false, "deprecated": deprecated,
      "fields": fields.map { f in
        ["name": f.name, "label": f.name, "kind": "float", "min": f.min, "max": f.max,
         "default": f.default, "value": f.value] as [String: Any]
      },
      "array_fields": [], "text_fields": [], "other_fields": 0,
    ]
    let data = try! JSONSerialization.data(withJSONObject: json)
    return try! JSONDecoder().decode(ModuleInfo.self, from: data)
  }

  // the ranges and defaults are darktable's (each params_t, cited in Adjust.swift)
  static let exposure = module("exposure", enabled: true,
                               [("mode", 0, 1, 0, 0), ("exposure", -18, 18, 0, 0.7)])
  static let temperature = module("temperature", enabled: true,
                                  [("red", 0, 8, 1, 2), ("green", 0, 8, 1, 1), ("blue", 0, 8, 1, 1.5)])
  static let colorbalancergb = module("colorbalancergb", [
    ("contrast", -1, 1, 0, 0), ("vibrance", -1, 1, 0, 0), ("saturation_global", -1, 1, 0, 0),
    ("brilliance_shadows", -1, 1, 0, 0), ("brilliance_highlights", -1, 1, 0, 0),
  ])
  static let contrastntexture = module("contrastntexture", [("gain_shadows", -5, 5, 0, 0),
                                                            ("gain_highlights", -5, 5, 0, 0)])
  static func sigmoid(on: Bool = true) -> ModuleInfo {
    module("sigmoid", enabled: on, [("display_white_target", 20, 1600, 100, 100),
                                    ("display_black_target", 0, 15, 0.0152, 0.0152)])
  }
  static func filmic(on: Bool = true) -> ModuleInfo {
    module("filmicrgb", enabled: on, [("black_point_source", -16, -0.1, -8, -8),
                                      ("white_point_source", 0.1, 16, 4, 4)])
  }
  static func agx(on: Bool = true) -> ModuleInfo {
    module("agx", enabled: on, [("range_black_relative_ev", -20, -0.1, -10, -10),
                                ("range_white_relative_ev", 0.1, 20, 6.5, 6.5)])
  }
  static func spektrafilm(on: Bool = true, _ values: [Spec] = []) -> ModuleInfo {
    let base: [Spec] = [("exposure_ev", -12, 12, 0, 0), ("grain_on", 0, 1, 1, 1), ("grain_amount", 0, 8, 1, 1)]
    let given = Set(values.map(\.name))
    return module("spektrafilm", enabled: on, base.filter { !given.contains($0.name) } + values)
  }

  /// a scene-referred pipe in darktable's order, tone mapped by `toneMappers`
  static func pipe(_ toneMappers: [ModuleInfo] = [sigmoid()], film: ModuleInfo = spektrafilm(on: false),
                   without: Set<String> = []) -> [ModuleInfo] {
    ([temperature, exposure, colorbalancergb, contrastntexture] + toneMappers + [film])
      .filter { !without.contains($0.op) }
  }

  static func stock(_ name: String, hash: UInt32, printing: Bool = false, positive: Bool = false,
                    times: [Double] = []) -> SpektrafilmPack.Stock {
    .init(stock: name, name: name, hash: hash, printing: printing, positive: positive, bw: false,
          targetPrint: printing ? "" : "paper", developmentTimes: times)
  }
  static let negative = stock("negative", hash: 11, times: [4, 6.5, 9])
  static let slide = stock("slide", hash: 12, positive: true)
  static let paper = stock("paper", hash: 21, printing: true)
  static let pack = SpektrafilmPack(state: .ok, directory: "/p", table: "t", stocks: [negative, slide, paper])
  static let noPack = SpektrafilmPack(state: .none, directory: "/p", table: "", stocks: [])

  // MARK: the table

  @Test func everyControlBelongsToItsSubGroupInTheDocsOrder() {
    #expect(A.Group.allCases.map(\.title) == ["Light", "White Balance", "Color", "Film"])
    #expect(A.controls(in: .whiteBalance) == [.whiteBalancePreset, .temperature, .tint])
    #expect(A.controls(in: .light) == [.exposure, .blackLevel, .contrast, .highlights, .shadows, .whites, .blacks])
    #expect(A.controls(in: .color) == [.vibrance, .saturation])
    #expect(A.controls(in: .film) == [.film, .filmStock, .paper, .filmFormat, .filmDevelopment,
                                      .paperDevelopment, .filmExposure, .grain])
    // undo steps are named for the control
    #expect(A.Control.whiteBalancePreset.undoName == "White Balance")
    #expect(A.Control.shadows.undoName == "Shadows")
    #expect(A.Control.filmExposure.undoName == "Film Exposure")
  }

  @Test func plainControlsMapToTheirModulesParameter() {
    func number(_ c: A.Control) -> (op: String, field: String?, scale: Double?, unit: String?) {
      let b = A.backing(of: c, toneMapper: .sigmoid)
      if case .number(let field, let t, let unit)? = b?.binding { return (b!.op, field, t.scale, unit) }
      return (b?.op ?? "", b?.field, nil, nil)
    }
    #expect(number(.exposure) == ("exposure", "exposure", 1, " EV"))
    #expect(number(.contrast) == ("colorbalancergb", "contrast", 100, "%"))
    #expect(number(.vibrance) == ("colorbalancergb", "vibrance", 100, "%"))
    #expect(number(.saturation) == ("colorbalancergb", "saturation_global", 100, "%"))
    #expect(number(.filmExposure) == ("spektrafilm", "exposure_ev", 1, " EV"))
    // Lightroom's Grain Amount: the strength, its switch set along (Adjust.grain)
    #expect(number(.grain) == ("spektrafilm", "grain_amount", 1, ""))

    #expect(A.backing(of: .whiteBalancePreset, toneMapper: nil) == .init(op: "temperature", binding: .menu("preset")))
    #expect(A.backing(of: .temperature, toneMapper: nil) == .init(op: "temperature", binding: .whiteBalance(.temperature)))
    #expect(A.backing(of: .tint, toneMapper: nil) == .init(op: "temperature", binding: .whiteBalance(.tint)))
    #expect(A.backing(of: .film, toneMapper: nil) == .init(op: "spektrafilm", binding: .enabled))
    #expect(A.backing(of: .filmStock, toneMapper: nil) == .init(op: "spektrafilm", binding: .menu("film_hash")))
    #expect(A.backing(of: .paper, toneMapper: nil) == .init(op: "spektrafilm", binding: .menu("paper_hash")))
    #expect(A.backing(of: .filmFormat, toneMapper: nil) == .init(op: "spektrafilm", binding: .menu("film_format_mm")))
    #expect(A.backing(of: .filmDevelopment, toneMapper: nil)
            == .init(op: "spektrafilm", binding: .menu("development_min")))
    #expect(A.backing(of: .paperDevelopment, toneMapper: nil)
            == .init(op: "spektrafilm", binding: .menu("print_development_min")))
  }

  @Test func highlightsAndShadowsSwitchBetweenTheirTwoBackings() {
    let local = A.backing(of: .shadows, toneMapper: .sigmoid, highlightsShadows: .contrastntexture)
    #expect(local?.op == "contrastntexture" && local?.field == "gain_shadows")
    #expect(A.backing(of: .highlights, toneMapper: .sigmoid, highlightsShadows: .contrastntexture)?.field
            == "gain_highlights")
    if case .number(_, let t, let unit)? = local?.binding { #expect(t.scale == 1 && unit == "") }
    let global = A.backing(of: .shadows, toneMapper: .sigmoid, highlightsShadows: .brilliance)
    #expect(global?.op == "colorbalancergb" && global?.field == "brilliance_shadows")
    #expect(A.backing(of: .highlights, toneMapper: .sigmoid, highlightsShadows: .brilliance)?.field
            == "brilliance_highlights")
    if case .number(_, let t, let unit)? = global?.binding { #expect(t.scale == 100 && unit == "%") }
  }

  // MARK: whites and blacks follow the tone mapper (2b)

  @Test func whitesAndBlacksMoveTheToneMappersOwnRange() {
    func field(_ c: A.Control, _ t: A.ToneMapper?) -> String? {
      A.backing(of: c, toneMapper: t).map { "\($0.op).\($0.field ?? "")" }
    }
    #expect(field(.blacks, .sigmoid) == "sigmoid.display_black_target")
    #expect(field(.whites, .sigmoid) == "sigmoid.display_white_target")
    #expect(field(.blacks, .filmicrgb) == "filmicrgb.black_point_source")
    #expect(field(.whites, .filmicrgb) == "filmicrgb.white_point_source")
    #expect(field(.blacks, .agx) == "agx.range_black_relative_ev")
    #expect(field(.whites, .agx) == "agx.range_white_relative_ev")
    #expect(A.backing(of: .whites, toneMapper: .film) == .init(op: "tonecurve", binding: .filmLevel))
    #expect(A.backing(of: .blacks, toneMapper: .film) == .init(op: "tonecurve", binding: .filmLevel))
    #expect(field(.whites, nil) == nil && field(.blacks, nil) == nil)
    // nothing else depends on the tone mapper
    #expect(field(.contrast, .film) == "colorbalancergb.contrast")
  }

  @Test func plusBrightensUnderEveryToneMapperAsAnOffsetFromTheDefault() throws {
    func transform(_ c: A.Control, _ t: A.ToneMapper) throws -> A.Transform {
      guard case .number(_, let tr, _)? = A.backing(of: c, toneMapper: t)?.binding else {
        Issue.record("no number for \(c) under \(t)"); throw CancellationError()
      }
      return tr
    }
    // filmic: a lower white exposure, or a lower black one, maps a given
    // scene value higher in its log range (filmicrgb.c:3937-3938)
    let fw = try transform(.whites, .filmicrgb)
    #expect(fw.shown(3, default: 4) == 1)
    #expect(fw.shown(4, default: 4) == 0)
    #expect(fw.stored(1, default: 4) == 3)
    let fb = try transform(.blacks, .filmicrgb)
    #expect(fb.shown(-10, default: -8) == 2)
    #expect(fb.stored(2, default: -8) == -10)
    // agx the same (agx.c:852-853)
    #expect(try transform(.whites, .agx).shown(5.5, default: 6.5) == 1)
    #expect(try transform(.blacks, .agx).shown(-11, default: -10) == 1)
    // sigmoid: a higher black target lifts the blacks (sigmoid.c:412)
    let sb = try transform(.blacks, .sigmoid)
    #expect(abs(sb.shown(0.5152, default: 0.0152) - 0.5) < 1e-12)
    #expect(sb.shown(0.0152, default: 0.0152) == 0)
    // absolute controls ignore the default
    let ex = try transform(.exposure, .sigmoid)
    #expect(ex.shown(0.7, default: 0) == 0.7 && ex.stored(-1, default: 0.7) == -1)
    #expect(try transform(.contrast, .sigmoid).shown(0.25, default: 0) == 25)
  }

  @Test func slidersSpanTheEverydayRangeInShownUnits() throws {
    func range(_ c: A.Control, _ m: ModuleInfo, _ t: A.ToneMapper? = .sigmoid) throws -> SliderRange {
      try #require(A.sliderRange(of: c, module: m, toneMapper: t))
    }
    // the doc's spans (design-adjust.md 2): darktable's soft ranges, typed
    // values out to the parameter's limits
    #expect(try range(.exposure, Self.exposure) == SliderRange(everyday: -5...5, limits: -18...18))
    #expect(try range(.contrast, Self.colorbalancergb) == SliderRange(everyday: -50...50, limits: -100...100))
    // Vibrance spans all of it, as Lightroom's does (darktable: ±50%)
    #expect(try range(.vibrance, Self.colorbalancergb) == SliderRange(everyday: -100...100, limits: -100...100))
    #expect(try range(.saturation, Self.colorbalancergb) == SliderRange(everyday: -100...100, limits: -100...100))
    #expect(try range(.shadows, Self.contrastntexture) == SliderRange(everyday: -2...2, limits: -5...5))
    // inverted: filmic's white 2...8 EV soft range (filmicrgb.c:4389) about
    // its default of 4, limits 0.1...16
    let w = try range(.whites, Self.filmic(), .filmicrgb)
    #expect(w.everyday == -4...2)
    #expect(abs(w.limits.lowerBound - -12) < 1e-9 && abs(w.limits.upperBound - 3.9) < 1e-9)
    // a control the tone mapper has no setting for has no slider
    #expect(A.sliderRange(of: .whites, module: Self.sigmoid(), toneMapper: .film) == nil)
  }

  // MARK: which tone mapper

  @Test func theToneMapperIsTheLastOneOnInPipeOrder() {
    #expect(A.toneMapper(in: Self.pipe([Self.sigmoid()])) == .sigmoid)
    #expect(A.toneMapper(in: Self.pipe([Self.filmic()])) == .filmicrgb)
    #expect(A.toneMapper(in: Self.pipe([Self.agx()])) == .agx)
    // off ones do not count
    #expect(A.toneMapper(in: Self.pipe([Self.sigmoid(on: false), Self.agx()])) == .agx)
    #expect(A.toneMapper(in: Self.pipe([Self.sigmoid(on: false), Self.filmic(on: false)])) == nil)
    // darktable allows more than one on: the last in the pipe maps last
    #expect(A.toneMapper(in: Self.pipe([Self.filmic(), Self.sigmoid()])) == .sigmoid)
    #expect(A.toneMapper(in: Self.pipe([Self.sigmoid(), Self.filmic()])) == .filmicrgb)
  }

  @Test func filmIsTheToneMapperOnlyWhenItRenders() {
    let on = Self.pipe([Self.sigmoid(on: false)], film: Self.spektrafilm())
    #expect(A.toneMapper(in: on, film: Self.pack) == .film)
    // without its data spektrafilm renders no film and the tone mapper it
    // would replace stays on (ViewTransforms.switching, filmUsable)
    let waiting = Self.pipe([Self.sigmoid()], film: Self.spektrafilm())
    #expect(A.toneMapper(in: waiting, film: Self.noPack) == .sigmoid)
    #expect(A.toneMapper(in: waiting, film: nil) == .sigmoid)
    #expect(A.toneMapper(in: waiting, film: Self.pack) == .film)
  }

  @Test func controlsActOnTheLastInstanceAndTheToneMapperThatIsOn() throws {
    let second = Self.module("exposure", instance: 1, [("mode", 0, 1, 0, 0), ("exposure", -18, 18, 0, 0)])
    let modules = Self.pipe() + [second]
    #expect(try #require(A.module(for: .exposure, in: modules)).id == "exposure#1")
    // whites and blacks go to the tone mapper that is on, not a later one
    // that is off
    let two = Self.pipe([Self.sigmoid(), Self.module("sigmoid", instance: 1, enabled: false)])
    #expect(try #require(A.module(for: .blacks, in: two)).id == "sigmoid#0")
    // a deprecated instance is no backing
    let old = Self.pipe(without: ["exposure"]) + [Self.module("exposure", deprecated: true)]
    #expect(A.module(for: .exposure, in: old) == nil)
  }

  // MARK: visibility (section 3 and the decisions)

  func visibility(_ c: A.Control, _ modules: [ModuleInfo], film: SpektrafilmPack? = pack,
                  image: ImageTraits = [.raw, .bayer],
                  highlightsShadows: A.HighlightsShadows = .contrastntexture) -> ParamRules.Visibility {
    A.visibility(of: c, in: modules, image: image, film: film, highlightsShadows: highlightsShadows)
  }

  @Test func blacksOnlyUnderSigmoidBothUnderFilmicAgxAndFilm() {
    let sigmoid = Self.pipe([Self.sigmoid()])
    #expect(visibility(.blacks, sigmoid) == .shown)
    #expect(visibility(.whites, sigmoid) == .hidden(because: "Sigmoid's white target only dims the image."))
    for mapper in [Self.filmic(), Self.agx()] {
      #expect(visibility(.whites, Self.pipe([mapper])) == .shown)
      #expect(visibility(.blacks, Self.pipe([mapper])) == .shown)
    }
    let film = Self.pipe([Self.sigmoid(on: false)], film: Self.spektrafilm())
    // shown before the curve after film is made (FilmLevels)
    let own = Self.module("tonecurve", enabled: true)
    for c in [A.Control.whites, .blacks] {
      #expect(visibility(c, film) == .hidden(because: "Needs the tone curve module."))
      #expect(visibility(c, film + [own]) == .shown)
      // a curve of the user's is not the sliders'
      #expect(A.module(for: c, in: film + [own], film: Self.pack) == nil)
      let made = film + [own, Self.module("tonecurve", instance: 1, multiName: FilmLevels.name)]
      #expect(A.module(for: c, in: made, film: Self.pack)?.id == "tonecurve#1")
      #expect(A.owned(by: c, toneMapper: .film) == .filmLevel)
    }
    let none = Self.pipe([Self.sigmoid(on: false)])
    #expect(visibility(.blacks, none) == .hidden(because: "Needs a tone mapper: sigmoid, filmic rgb or AgX."))
  }

  @Test func aControlIsHiddenWhenItsModuleIsMissingButNotWhenItIsOff() {
    let full = Self.pipe()
    // colorbalancergb and contrastntexture are off: the controls stay,
    // touching one turns its module on
    for c in [A.Control.contrast, .highlights, .shadows, .vibrance, .saturation] {
      #expect(visibility(c, full) == .shown)
    }
    let noLocal = Self.pipe(without: ["contrastntexture"])
    #expect(visibility(.shadows, noLocal) == .hidden(because: "Needs the contrast & texture module."))
    #expect(visibility(.highlights, noLocal) == .hidden(because: "Needs the contrast & texture module."))
    // brilliance does not need it
    #expect(visibility(.shadows, noLocal, highlightsShadows: .brilliance) == .shown)
    #expect(visibility(.contrast, Self.pipe(without: ["colorbalancergb"]))
            == .hidden(because: "Needs the color balance rgb module."))
    #expect(visibility(.exposure, Self.pipe(without: ["exposure"])) == .hidden(because: "Needs the exposure module."))
    #expect(visibility(.temperature, Self.pipe(without: ["temperature"]))
            == .hidden(because: "Needs the white balance module."))
    #expect(visibility(.film, Self.pipe(without: ["spektrafilm"])) == .hidden(because: "Needs the spektrafilm module."))
    // a deprecated module counts as missing
    let old = Self.pipe(without: ["exposure"]) + [Self.module("exposure", deprecated: true)]
    #expect(visibility(.exposure, old) == .hidden(because: "Needs the exposure module."))
  }

  @Test func theBackingModulesOwnRulesStillApply() {
    // exposure.c gui_changed: in deflicker mode the exposure slider is not
    // used (ParamRules)
    let deflicker = Self.pipe(without: ["exposure"])
      + [Self.module("exposure", enabled: true, [("mode", 0, 1, 0, 1), ("exposure", -18, 18, 0, 0)])]
    #expect(visibility(.exposure, deflicker) == .hidden(because: "Applies in manual mode."))
    // the black level sits outside exposure.c's mode stack: shown in both
    let withBlack = Self.pipe(without: ["exposure"])
      + [Self.module("exposure", enabled: true, [("mode", 0, 1, 0, 1), ("black", -1, 1, 0, 0), ("exposure", -18, 18, 0, 0)])]
    #expect(visibility(.blackLevel, withBlack) == .shown)
    // color calibration adapting to its own illuminant takes over the
    // multipliers (F5's lock); the preset menu stays
    let cat = Self.module("channelmixerrgb", enabled: true, [("illuminant", 0, 12, 1, 3), ("adaptation", 0, 4, 1, 1)])
    #expect(visibility(.temperature, Self.pipe() + [cat]) == .hidden(because: ParamRules.colorCalibrationSetsWhiteBalance))
    #expect(visibility(.tint, Self.pipe() + [cat]) == .hidden(because: ParamRules.colorCalibrationSetsWhiteBalance))
    #expect(visibility(.whiteBalancePreset, Self.pipe() + [cat]) == .shown)
    // the scene-referred default: from white balance (DT_ILLUMINANT_FROM_WB,
    // illuminants.h:37)
    let fromWB = Self.module("channelmixerrgb", enabled: true, [("illuminant", 0, 12, 1, 11), ("adaptation", 0, 4, 1, 1)])
    #expect(visibility(.temperature, Self.pipe() + [fromWB]) == .shown)
  }

  @Test func filmCollapsesToItsSwitchWhileOff() {
    let off = Self.pipe()
    #expect(visibility(.film, off) == .shown)
    for c in A.controls(in: .film) where c != .film {
      #expect(visibility(c, off) == .hidden(because: "Applies with film emulation on."))
    }
    // the rest of Adjust stays: it feeds the film
    let on = Self.pipe([Self.sigmoid(on: false)], film: Self.spektrafilm())
    for c in [A.Control.exposure, .contrast, .shadows, .vibrance, .saturation, .temperature] {
      #expect(visibility(c, on) == .shown)
    }
  }

  @Test func filmWithoutItsDataShowsOnlyTheSwitch() {
    let on = Self.pipe([Self.sigmoid()], film: Self.spektrafilm())
    #expect(visibility(.film, on, film: Self.noPack) == .shown)
    for c in A.controls(in: .film) where c != .film {
      #expect(visibility(c, on, film: Self.noPack) == .hidden(because: "Needs the film data."))
      #expect(visibility(c, on, film: nil) == .hidden(because: "Needs the film data."))
    }
    // and whites/blacks follow sigmoid, which stays on
    #expect(visibility(.blacks, on, film: Self.noPack) == .shown)
  }

  @Test func filmSettingsFollowTheStocks() {
    func film(_ values: [Spec]) -> [ModuleInfo] {
      Self.pipe([Self.sigmoid(on: false)], film: Self.spektrafilm(values))
    }
    let negative = film([("film_hash", 0, 4e9, 0, 11), ("paper_hash", 0, 4e9, 0, 21), ("scan_film", 0, 1, 0, 0)])
    for c in [A.Control.filmStock, .paper, .filmFormat, .filmDevelopment, .filmExposure, .grain] {
      #expect(visibility(c, negative) == .shown)
    }
    // the paper is characterized at one time (StockPickers, SpektrafilmControls.swift)
    #expect(visibility(.paperDevelopment, negative)
            == .hidden(because: "This paper is characterized at one development time."))
    let slide = film([("film_hash", 0, 4e9, 0, 12), ("scan_film", 0, 1, 0, 0)])
    #expect(visibility(.filmDevelopment, slide)
            == .hidden(because: "This film is characterized at one development time."))
    #expect(visibility(.paper, slide) == .hidden(because: "Slide film isn't printed."))
    let scanned = film([("film_hash", 0, 4e9, 0, 11), ("scan_film", 0, 1, 0, 1)])
    #expect(visibility(.paperDevelopment, scanned) == .hidden(because: "Doesn't apply while the film is scanned."))
    // Grain stays with grain off, at 0: it is the switch too, where
    // spektrafilm's strength applies with grain on only
    let noGrain = film([("film_hash", 0, 4e9, 0, 11), ("grain_on", 0, 1, 1, 0)])
    #expect(visibility(.grain, noGrain) == .shown)
  }

  // the stock rules on their own, as the module's pickers ask them too
  // (StockPickers, SpektrafilmControls.swift): one place for both
  @Test func filmMenusFollowTheStocksWhereverTheyShow() {
    let pack = Self.pack
    let negative: [String: Double] = ["film_hash": 11, "paper_hash": 21, "scan_film": 0]
    #expect(A.filmVisibility(of: .paper, values: negative, film: pack) == .shown)
    #expect(A.filmVisibility(of: .filmDevelopment, values: negative, film: pack) == .shown)
    #expect(A.filmVisibility(of: .paperDevelopment, values: negative, film: pack)
            == .hidden(because: "This paper is characterized at one development time."))
    let slide: [String: Double] = ["film_hash": 12, "scan_film": 0]
    #expect(A.filmVisibility(of: .paper, values: slide, film: pack) == .hidden(because: "Slide film isn't printed."))
    #expect(A.filmVisibility(of: .filmDevelopment, values: slide, film: pack)
            == .hidden(because: "This film is characterized at one development time."))
    let scanned: [String: Double] = ["film_hash": 11, "scan_film": 1]
    #expect(A.filmVisibility(of: .paperDevelopment, values: scanned, film: pack)
            == .hidden(because: "Doesn't apply while the film is scanned."))
    // the others have no stock rule
    #expect(A.filmVisibility(of: .filmStock, values: slide, film: pack) == .shown)
    #expect(A.filmVisibility(of: .grain, values: slide, film: pack) == .shown)
  }
}

/// the table against the engine's own modules: every parameter it names
/// exists with the limits Adjust.swift cites
@Suite(.serialized) @MainActor
struct AdjustEngineTests {
  @Test func everyBackingParameterExistsInTheEngine() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let modules = session.modules()
    func field(_ op: String, _ name: String) -> ParamField? {
      modules.first { $0.op == op && !$0.deprecated }?.fields.first { $0.name == name }
    }
    var checked = 0
    for control in Adjust.Control.allCases {
      for mapper in Adjust.ToneMapper.allCases {
        for hs in Adjust.HighlightsShadows.allCases {
          guard let backing = Adjust.backing(of: control, toneMapper: mapper, highlightsShadows: hs),
                let name = backing.field else { continue }
          #expect(field(backing.op, name) != nil, "\(backing.op).\(name)")
          checked += 1
        }
      }
    }
    #expect(checked > 0)
    // the limits the transforms and spans assume
    let limits: [(String, String, ClosedRange<Double>)] = [
      ("exposure", "exposure", -18...18), ("colorbalancergb", "contrast", -1...1),
      ("colorbalancergb", "vibrance", -1...1), ("colorbalancergb", "saturation_global", -1...1),
      ("colorbalancergb", "brilliance_shadows", -1...1), ("contrastntexture", "gain_shadows", -5...5),
      ("contrastntexture", "gain_highlights", -5...5), ("sigmoid", "display_black_target", 0...15),
      ("filmicrgb", "white_point_source", 0.1...16), ("agx", "range_black_relative_ev", -20...(-0.1)),
      ("spektrafilm", "exposure_ev", -12...12),
    ]
    for (op, name, range) in limits {
      let f = try #require(field(op, name), "\(op).\(name)")
      #expect(abs((f.min ?? .nan) - range.lowerBound) < 1e-5 && abs((f.max ?? .nan) - range.upperBound) < 1e-5,
              "\(op).\(name)")
    }
    // every module Adjust uses is built into the engine
    let values = Adjust.Control.allCases.map {
      Adjust.visibility(of: $0, in: modules, image: session.image, film: nil, highlightsShadows: .contrastntexture)
    }
    for (control, v) in zip(Adjust.Control.allCases, values) {
      if case .hidden(let reason) = v { #expect(!reason.hasSuffix(" module."), "\(control): \(reason)") }
    }
  }
}
