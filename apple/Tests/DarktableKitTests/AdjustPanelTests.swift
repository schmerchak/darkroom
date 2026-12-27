import Foundation
import Testing
@testable import DarktableKit

/// the Adjust panel as listed (.agents/design-adjust.md, A2): its
/// sub-groups, which open and close, and the rows they take
struct AdjustPanelTests {
  typealias A = Adjust

  // White Balance, then Light with Exposure and Contrast, since A3
  // Highlights and Shadows after Contrast, since A4 Whites and Blacks, and
  // since A5 Vibrance and Saturation, and since A6 Film: its
  // switch, the stock and development menus, film exposure and grain. the
  // format stays in the module
  // (F85: Light first, then White Balance, as the user asked; exposure's
  // black level right after Exposure. F78: Presence as Lightroom's, Texture
  // and Clarity ahead of Vibrance and Saturation)
  @Test func thePanelHasLightWhiteBalancePresenceAndFilm() {
    let listed = A.listed(visible: { _ in true }, open: { _ in true })
    #expect(listed.map(\.group) == [.light, .whiteBalance, .presence, .film])
    #expect(listed.map(\.controls) == [[.exposure, .blackLevel, .contrast, .highlights, .shadows, .whites, .blacks],
                                       [.whiteBalancePreset, .temperature, .tint],
                                       [.texture, .clarity, .vibrance, .saturation],
                                       [.film, .filmStock, .paper, .filmDevelopment, .paperDevelopment,
                                        .filmFormat, .filmExposure, .grain]])
  }

  // the menus Adjust draws itself, and the switch in Film's header; the
  // rest are rows of the generic kind
  @Test func filmMenusAreDrawnByThePickers() {
    #expect(A.Control.film.ownControl && A.Control.filmStock.ownControl && A.Control.paper.ownControl)
    #expect(A.Control.filmDevelopment.ownControl && A.Control.paperDevelopment.ownControl)
    #expect(!A.Control.filmExposure.ownControl && !A.Control.grain.ownControl)
    #expect(!A.Control.exposure.ownControl)
  }

  // Vibrance and Saturation are color balance rgb's global vibrance and
  // saturation (colorbalancergb.c:98, :82), in percent, steps named for them
  @Test func vibranceAndSaturationAreColorBalanceRGB() throws {
    for (control, field) in [(A.Control.vibrance, "vibrance"), (.saturation, "saturation_global")] {
      let backing = try #require(A.backing(of: control, toneMapper: .sigmoid))
      #expect(backing.op == "colorbalancergb")
      #expect(backing.field == field)
    }
    #expect(A.Control.vibrance.undoName == "Vibrance")
    #expect(A.Control.saturation.undoName == "Saturation")
  }

  // Whites and Blacks show as offsets from the image's default, "+"
  // brightening, in the module row's units and decimals
  @Test func whitesAndBlacksShowAsOffsetsThatBrighten() throws {
    func display(_ c: A.Control, _ m: ModuleInfo, _ t: A.ToneMapper) throws -> (FieldDisplay, ParamField) {
      let name = try #require(A.backing(of: c, toneMapper: t)?.field)
      let field = try #require(m.fields.first { $0.name == name })
      let row = ParamRules.display(of: field, op: m.op, values: m.values)
      return (try #require(A.display(of: c, field: field, row: row, toneMapper: t)), field)
    }
    let (fw, fwField) = try display(.whites, AdjustTests.filmic(), .filmicrgb)
    #expect(fw.shown(fwField.defaultValue) == 0)
    #expect(fw.shown(3) == 1)
    #expect(abs(fw.stored(1) - 3) < 1e-12)
    #expect(fw.unit == " EV")
    #expect(fw.defaultValue == nil)
    #expect(fw.range == 0.1...16)
    let (ab, _) = try display(.blacks, AdjustTests.agx(), .agx)
    #expect(ab.shown(-11) == 1)
    let (sb, sbField) = try display(.blacks, AdjustTests.sigmoid(), .sigmoid)
    #expect(abs(sb.shown(sbField.defaultValue)) < 1e-12)
    #expect(abs(sb.shown(0.5152) - 0.5) < 1e-12)
    #expect(sb.unit == "%")
    // sigmoid's row shows its black target to 4 decimals (sigmoid.c:1018)
    #expect(sb.fractionLength == 4)
    // the other controls show as their module rows do
    let ex = AdjustTests.exposure
    let exField = try #require(ex.fields.first { $0.name == "exposure" })
    let row = try #require(ParamRules.display(of: exField, op: "exposure", values: [:]))
    #expect(A.display(of: .exposure, field: exField, row: row, toneMapper: .sigmoid) == row)
  }

  /// where darktable's row has two decimals too. what is stored stays exact
  @Test func percentagesAreWholeNumbers() throws {
    let details = AdjustTests.module("contrastntexture", [("gain_medium", -1.5, 1.5, 0, 0), ("gain_coarse", -1.5, 1.5, 0, 0)])
    for control in [A.Control.contrast, .texture, .clarity, .vibrance, .saturation] {
      let backing = try #require(A.backing(of: control, toneMapper: .sigmoid))
      let module = backing.op == details.op ? details : AdjustTests.colorbalancergb
      let field = try #require(module.fields.first { $0.name == backing.field })
      let row = try #require(ParamRules.display(of: field, op: module.op, values: [:]))
      let shown = try #require(A.display(of: control, field: field, row: row, toneMapper: .sigmoid))
      #expect(shown.fractionLength == 0, "\(control)")
      #expect(shown.unit == "%" && shown.range == row.range)
      #expect(shown.stored(12.4) == row.stored(12.4))
    }
  }

  // F77: under sigmoid, Blacks' slider is centered on the image's default,
  // as Lightroom's: its left half runs from the default down to the
  // limit, its right half up to the slider's end, each linear
  @Test func sigmoidBlacksAreCenteredOnTheDefault() throws {
    let m = AdjustTests.sigmoid()
    let field = try #require(m.fields.first { $0.name == "display_black_target" })
    let row = ParamRules.display(of: field, op: "sigmoid", values: [:])
    let center = try #require(A.sliderCenter(of: .blacks, field: field, row: row, toneMapper: .sigmoid))
    #expect(center == 0.0152)
    // the other tone mappers' ends, and the other controls, run straight
    let filmic = AdjustTests.filmic()
    let black = try #require(filmic.fields.first { $0.name == "black_point_source" })
    #expect(A.sliderCenter(of: .blacks, field: black, row: nil, toneMapper: .filmicrgb) == nil)
    let ex = try #require(AdjustTests.exposure.fields.first { $0.name == "exposure" })
    #expect(A.sliderCenter(of: .exposure, field: ex, row: nil, toneMapper: .sigmoid) == nil)

    let slider = CenteredSlider(center: center)
    let span = 0.0...1.0
    #expect(slider.position(of: center, in: span) == 0)
    #expect(slider.position(of: 0, in: span) == -1)
    #expect(slider.position(of: 1, in: span) == 1)
    #expect(abs(slider.position(of: 0.0076, in: span) - -0.5) < 1e-12)
    #expect(abs(slider.position(of: 0.5076, in: span) - 0.5) < 1e-12)
    for p in [-1, -0.25, 0, 0.3, 1.0] {
      #expect(abs(slider.position(of: slider.value(at: p, in: span), in: span) - p) < 1e-12)
    }
    #expect(slider.value(at: -1, in: span) == 0 && slider.value(at: 1, in: span) == 1)
    // stretched to show a typed 4%: the right half reaches it
    #expect(slider.value(at: 1, in: 0...4) == 4)
    // a center at an end leaves that half nothing to span
    #expect(CenteredSlider(center: 0).value(at: -0.5, in: span) == 0)
    #expect(CenteredSlider(center: 0).position(of: 0, in: span) == 0)
  }

  // A3 measured contrastntexture's cost on the ARW at 900x600 (about 9 ms
  // added to a draft pass) under the user's 10 ms rule: it backs them
  @Test func highlightsAndShadowsAreContrastAndTexture() {
    #expect(A.backing(of: .shadows, toneMapper: .sigmoid)?.op == "contrastntexture")
    #expect(A.Control.highlights.undoName == "Highlights")
  }

  // a closed sub-group lists its header alone; one with nothing to show
  // is left out, header and all
  @Test func closedAndEmptySubGroups() {
    let listed = A.listed(visible: { $0.group == .whiteBalance }, open: { $0 != .whiteBalance })
    #expect(listed.map(\.group) == [.whiteBalance])
    #expect(listed.first?.open == false)
    #expect(listed.map(\.rows) == [1])
    let open = A.listed(visible: { $0 != .tint }, open: { _ in true })
    #expect(open.map(\.rows) == [8, 3, 5, 9])
  }

  // F77: Grain is one Amount slider, as Lightroom's: 0 is grain off, and
  // moving it up turns grain on at that strength, in one step "Grain"
  @Test func grainIsOneAmountSlider() {
    #expect(A.Control.grain.label == "Grain")
    #expect(A.Control.grain.undoName == "Grain")
    #expect(A.grainAmount(["grain_on": 1, "grain_amount": 0.7]) == 0.7)
    #expect(A.grainAmount(["grain_on": 0, "grain_amount": 0.7]) == 0)
    #expect(A.grain(0.5) == ["grain_on": 1, "grain_amount": 0.5])
    // off keeps the strength, which the module's switch brings back
    #expect(A.grain(0) == ["grain_on": 0])
    #expect(A.grain(-1) == ["grain_on": 0])
  }

  // F77: Film's format is in the panel, a menu of its own (StockPickers),
  // shown with any stock: none of the pack's profiles names its formats,
  // and darktable offers every still and cine format with each
  // (spektrafilm.c:549-562)
  @Test func filmsFormatIsAMenuOfTheFilmGroup() throws {
    #expect(A.Control.filmFormat.ownControl)
    #expect(A.Control.filmFormat.undoName == "Format")
    #expect(A.owned(by: .filmFormat, toneMapper: nil) == .fields(["film_format_mm"]))
    #expect(FilmFormat.still.count + FilmFormat.cine.count > 1)
    let found = InspectorSearch.results("format", in: A.searchEntries(showHidden: false) { _ in .shown })
    #expect(found.map(\.title) == ["Adjust › Film › Format"])
  }

  // while the list fills, a sub-group goes in a few controls at a time,
  // its header first: Light's seven rows at once stalled an open (F79)
  @Test func aSubGroupFillsAFewControlsAtATime() throws {
    let light = try #require(A.listed(visible: { _ in true }, open: { _ in true }).first { $0.group == .light })
    #expect(light.prefix(0).controls.isEmpty)
    #expect(light.prefix(0).rows == 1)
    #expect(light.prefix(2).controls == [.exposure, .blackLevel])
    #expect(light.prefix(2).rows == 3)
    #expect(light.prefix(20) == light)
  }

  // each sub-group stays as the user left them, open at first
  @Test func openStateIsRememberedPerSubGroup() throws {
    let defaults = Fixture.defaults()
    #expect(A.Group.allCases.allSatisfy { AdjustSection.load($0, from: defaults) })
    AdjustSection.save(.light, open: false, to: defaults)
    #expect(!AdjustSection.load(.light, from: defaults))
    #expect(AdjustSection.load(.whiteBalance, from: defaults))
    let keys = A.Group.allCases.map { AdjustSection.key($0) }
    #expect(Set(keys).count == keys.count)
    #expect(!keys.contains(GroupSection.key(.favorites)) && !keys.contains(GroupSection.key(.rest)))
  }

  // A7: a sub-group's reset sets back what its controls own: white
  // balance the whole module (its preset and multipliers are one choice),
  // the other controls their own parameter under the tone mapper on, and
  // Film's switch nothing (a reset keeps switches as they are)
  @Test func aResetSetsBackWhatTheControlsOwn() {
    #expect(A.owned(by: .temperature, toneMapper: .sigmoid) == .module)
    #expect(A.owned(by: .whiteBalancePreset, toneMapper: nil) == .module)
    #expect(A.owned(by: .exposure, toneMapper: nil) == .fields(["exposure"]))
    #expect(A.owned(by: .whites, toneMapper: .filmicrgb) == .fields(["white_point_source"]))
    #expect(A.owned(by: .whites, toneMapper: nil) == .nothing)
    // AgX's Whites moves its shoulder too, Blacks its toe (Adjust.AgxEnd)
    #expect(A.owned(by: .whites, toneMapper: .agx) == .fields(["range_white_relative_ev", "curve_shoulder_power"]))
    #expect(A.owned(by: .blacks, toneMapper: .agx) == .fields(["range_black_relative_ev", "curve_toe_power"]))
    #expect(A.owned(by: .grain, toneMapper: nil) == .fields(["grain_on", "grain_amount"]))
    #expect(A.owned(by: .film, toneMapper: nil) == .nothing)
  }

  // a film or paper menu owns all a choice in it sets: a slide chosen
  // switches scanning on, and the film set back must switch it off
  @Test func theFilmMenusOwnWhatTheirChoicesSet() throws {
    let pack = SpektrafilmTests.pack
    let slide = try #require(pack.stocks.first { $0.positive && !$0.printing })
    let negative = try #require(pack.stocks.first { !$0.positive && !$0.printing })
    let printing = try #require(pack.stocks.first { $0.printing })
    let values = ["film_hash": Double(negative.hash), "paper_hash": 0.0, "scan_film": 0.0]
    guard case .fields(let film) = A.owned(by: .filmStock, toneMapper: nil),
          case .fields(let paper) = A.owned(by: .paper, toneMapper: nil) else {
      Issue.record("the menus own settings"); return
    }
    #expect(Set(pack.choose(film: slide, values).keys).isSubset(of: film))
    for choice in [SpektrafilmPack.PaperChoice.scan, .automatic, .stock(printing.hash)] {
      #expect(Set(pack.choose(paper: choice, values).keys).isSubset(of: paper))
    }
  }

  // the values a reset sets: the settings off their defaults, and what
  // darktable moves with them (ToneRange): filmic's hardness follows its
  // white and black with auto hardness on
  @Test func aResetMovesWhatDarktableMovesAlong() throws {
    let starting = ["white_point_source": 6.0, "black_point_source": -8.0, "output_power": 4.0]
    #expect(A.resetting(["exposure"], of: "exposure", values: ["exposure": 0.7], starting: { _ in 0.7 }).isEmpty)
    #expect(A.resetting(["exposure"], of: "exposure", values: ["exposure": 1.5], starting: { _ in 0.7 })
              == ["exposure": 0.7])
    let values = ["white_point_source": 8.0, "black_point_source": -8.0, "output_power": 5.0,
                  "auto_hardness": 1.0, "grey_point_target": 18.45]
    let change = A.resetting(["white_point_source", "black_point_source"], of: "filmicrgb", values: values,
                             starting: { starting[$0] ?? 0 })
    #expect(change["white_point_source"] == 6)
    #expect(change["black_point_source"] == nil)
    let power = try #require(change["output_power"])
    #expect(abs(power - log(0.1845) / log(8.0 / 14.0)) < 1e-12)
  }

  // A7: Adjust's controls are found by the search under "Adjust ›" and
  // their sub-group, hidden ones with their reason, and a sub-group by its
  // name while it has a control to show. Film's switch is its header
  @Test func theSearchFindsAdjustsControls() throws {
    let entries = A.searchEntries(showHidden: false) { control in
      switch control {
      case .whites: .hidden(because: "Needs a tone mapper.")
      case .film: .shown
      default: control.group == .film ? .hidden(because: "Applies with film emulation on.") : .shown
      }
    }
    #expect(entries.map(\.id) == ["adjust.light", "adjust.whiteBalance", "adjust.presence", "adjust.film"])
    let light = try #require(entries.first { $0.id == "adjust.light" })
    #expect(light.name == "Adjust › Light")
    #expect(light.leads)
    #expect(light.settings.map(\.name) == ["exposure", "blackLevel", "contrast", "highlights", "shadows", "whites",
                                            "blacks"])
    #expect(light.settings.first { $0.name == "whites" }?.hidden == "Needs a tone mapper.")
    let film = try #require(entries.first { $0.id == "adjust.film" })
    #expect(!film.settings.contains { $0.name == "film" })
    #expect(film.nameCounts)
    let found = InspectorSearch.results("shad", in: entries)
    #expect(found.map(\.title) == ["Adjust › Light › Shadows"])
    #expect(A.target(module: found[0].module, setting: found[0].setting) == A.Target(group: .light, control: .shadows))
    #expect(A.target(module: "adjust.film", setting: nil) == A.Target(group: .film, control: nil))
    let stock = InspectorSearch.results("stock", in: A.searchEntries(showHidden: false) { _ in .shown })
    #expect(stock.map(\.title) == ["Adjust › Film › Stock"])
    #expect(A.target(module: "exposure#0", setting: "exposure") == nil)
  }

  // F85: exposure's black level correction (exposure.c:69), shown as the
  // module's row shows it, owned by its own parameter; it stays in both
  // of exposure's modes, outside the manual/automatic stack
  @Test func blackLevelIsExposuresBlackLevelCorrection() throws {
    let backing = try #require(A.backing(of: .blackLevel, toneMapper: .sigmoid))
    #expect(backing.op == "exposure")
    #expect(backing.binding == .number("black", A.Transform(), unit: ""))
    #expect(A.Control.blackLevel.group == .light)
    #expect(A.Control.blackLevel.label == "Black level")
    #expect(A.Control.blackLevel.undoName == "Black Level")
    #expect(A.owned(by: .blackLevel, toneMapper: nil) == .fields(["black"]))
    #expect(A.Control.named("Black level") == .blackLevel)
    let found = InspectorSearch.results("black level", in: A.searchEntries(showHidden: false) { _ in .shown })
    #expect(found.map(\.title) == ["Adjust › Light › Black level"])
  }

  // the channel names a control by its id or its label
  @Test func controlsAreFoundByName() {
    #expect(A.Control.named("contrast") == .contrast)
    #expect(A.Control.named("Exposure") == .exposure)
    #expect(A.Control.named("whiteBalancePreset") == .whiteBalancePreset)
    #expect(A.Control.named("Film exposure") == .filmExposure)
    // the switch is Film; its stock menu Stock, its step still Film
    #expect(A.Control.named("Film") == .film)
    #expect(A.Control.named("Stock") == .filmStock)
    #expect(A.Control.filmStock.undoName == "Film")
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
    for control in [Adjust.Control.exposure, .blackLevel, .contrast, .highlights, .shadows, .texture, .clarity, .vibrance,
                    .saturation] {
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

  // the settings ToneRange keeps in step are the engine's
  @Test func toneRangeSettingsExist() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let modules = session.modules()
    for (op, names) in [("filmicrgb", ["auto_hardness", "output_power", "grey_point_target", "white_point_source",
                                       "black_point_source"]),
                        ("agx", ["curve_pivot_x", "range_black_relative_ev", "range_white_relative_ev"])] {
      let m = try #require(modules.first { $0.op == op && !$0.deprecated })
      for name in names { #expect(m.fields.contains { $0.name == name }, "\(op).\(name)") }
    }
    let power = try #require(modules.first { $0.op == "filmicrgb" }?.fields.first { $0.name == "output_power" })
    #expect(power.min == 1 && power.max == 10)
  }
}

/// Texture and Clarity: contrast & texture's own middle and coarse details,
/// in the instance Highlights and Shadows use
@Suite(.serialized) @MainActor
struct PresenceEngineTests {
  static let op = "contrastntexture"

  /// how far a level is from its neighbors `step` pixels away, on average
  private func contrast(_ f: Frame, _ step: Int) -> Double {
    var sum = 0.0, n = 0.0
    func level(_ x: Int, _ y: Int) -> Double { log2(max(Double(f.pixels[4 * (y * f.width + x) + 1]), 1e-3)) }
    for y in stride(from: 0, to: f.height, by: 2) {
      for x in 0..<f.width - step {
        sum += abs(level(x + step, y) - level(x, y))
        n += 1
      }
    }
    return sum / n
  }

  @Test(arguments: ["raw", "jpeg"]) func theySoftenAndCrispenAndAre0AtTheStart(_ kind: String) throws {
    let path: String
    if kind == "raw" { path = Fixture.raw } else {
      let url = Fixture.scratch.appending(path: "presence-\(UUID().uuidString).jpg")
      try PhotoTrashTests.picture.write(to: url)
      path = url.path
    }
    let s = try #require(Fixture.engine.open(path: path))
    s.setViewport(width: 600, height: 400)
    let start = try #require(s.render())
    #expect(s.isEnabled(op: Self.op) == false)
    for field in ["gain_medium", "gain_coarse"] {
      #expect(s.set(op: Self.op, field: field, value: 1))
      let more = try #require(s.render())
      #expect(s.set(op: Self.op, field: field, value: -1))
      let less = try #require(s.render())
      #expect(s.set(op: Self.op, field: field, value: 0))
      let none = try #require(s.render())
      // on at 0 it changes nothing that shows: under a tenth of a level
      #expect(zip(none.pixels, start.pixels).allSatisfy { abs($0 - $1) < 4e-4 }, "\(field)")
      if kind == "raw" {
        #expect(contrast(more, 4) > 1.05 * contrast(none, 4), "\(field)")
        #expect(contrast(less, 4) < 0.95 * contrast(none, 4), "\(field)")
      }
    }
  }

  // what the user set by hand in the module is what Adjust shows, and
  // Adjust's reset leaves the module's other settings
  @Test func theModuleSetByHand() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.set(op: Self.op, field: "gain_medium", value: 1.4)
    s.set(op: Self.op, field: "gain_fine", value: 0.3)
    s.sync()
    let modules = Adjust.Modules(s.modules(), image: s.image, film: nil)
    let context = try #require(modules.context(for: .texture))
    #expect(context.module.op == Self.op && context.module.enabled)
    #expect(abs((context.values["gain_medium"] ?? 0) - 1.4) < 1e-6)
    #expect(modules.context(for: .shadows)?.module.id == context.module.id)
    #expect(Adjust.owned(by: .texture, toneMapper: .sigmoid) == .fields(["gain_medium"]))
    #expect(Adjust.owned(by: .clarity, toneMapper: .sigmoid) == .fields(["gain_coarse"]))
  }
}
