import Testing
@testable import DarktableKit

fileprivate typealias Entry = InspectorSearch.Entry
fileprivate typealias Setting = InspectorSearch.Setting

struct InspectorSearchTests {
  fileprivate let rawprepare = Entry(id: "rawprepare#0", name: "Raw black/white point", settings: [
    Setting(name: "crop_left", label: "Crop left"), Setting(name: "crop_top", label: "Crop top"),
    Setting(name: "white_point", label: "White point"),
  ])

  @Test func aSettingIsListedUnderItsModule() {
    let found = InspectorSearch.results("crop", in: [rawprepare])
    #expect(found.map(\.title) == ["Raw black/white point › Crop left", "Raw black/white point › Crop top"])
    #expect(found.map(\.setting) == ["crop_left", "crop_top"])
    #expect(found.allSatisfy { $0.module == "rawprepare#0" })
  }

  // a module found by name is one row, not one per setting
  @Test func aModuleIsListedByItsName() {
    let found = InspectorSearch.results("raw black", in: [rawprepare])
    #expect(found.map(\.title) == ["Raw black/white point"])
    #expect(found.first?.setting == nil)
  }

  @Test func bothTheModuleAndItsSettingsCanMatch() {
    let exposure = Entry(id: "exposure#0", name: "Exposure", settings: [
      Setting(name: "black", label: "Black level correction"), Setting(name: "exposure", label: "Exposure"),
    ])
    #expect(InspectorSearch.results("exp", in: [exposure]).map(\.title) == ["Exposure", "Exposure › Exposure"])
  }

  @Test func caseAndAccentsAreIgnored() {
    #expect(InspectorSearch.results("CROP", in: [rawprepare]).count == 2)
    #expect(InspectorSearch.fit("eclair", in: "Lumière Éclair") == .wordStart)
  }

  @Test func nothingFoundIsEmpty() {
    #expect(InspectorSearch.results("zzz", in: [rawprepare]).isEmpty)
    #expect(InspectorSearch.results("", in: [rawprepare]).isEmpty)
  }

  // a module with nothing to show is not offered for its name
  @Test func aNameMatchNeedsSettings() {
    let empty = Entry(id: "x#0", name: "Exposure", settings: [], nameCounts: false)
    #expect(InspectorSearch.results("exp", in: [empty]).isEmpty)
  }

  // a second instance is found by its own name and by its module's, and
  // listed under its title
  @Test func anInstanceIsFoundByEitherName() {
    let pull = Entry(id: "exposure#2", name: "Pull", searchable: "Pull exposure",
                     settings: [Setting(name: "exposure", label: "Exposure")])
    #expect(InspectorSearch.results("pull", in: [pull]).map(\.title) == ["Pull"])
    #expect(InspectorSearch.results("expos", in: [pull]).map(\.title) == ["Pull", "Pull › Exposure"])
  }

  // a hidden setting is listed with the reason it is hidden
  @Test func aHiddenSettingKeepsItsReason() {
    let demosaic = Entry(id: "demosaic#0", name: "Demosaic", settings: [
      Setting(name: "median_thrs", label: "Edge threshold", hidden: "Applies with the PPG method."),
    ])
    let found = InspectorSearch.results("edge", in: [demosaic])
    #expect(found.map(\.reason) == ["Applies with the PPG method."])
  }
}

struct InspectorSearchRankTests {
  @Test func fitsInsideAWordToo() {
    #expect(InspectorSearch.fit("light", in: "Highlights") == .inside)
    #expect(InspectorSearch.fit("or", in: "Color") == .inside)
    #expect(InspectorSearch.fit("white", in: "raw black/white point") == .wordStart)
    #expect(InspectorSearch.fit("raw", in: "Raw black/white point") == .wordStart)
    #expect(InspectorSearch.fit("zz", in: "Color") == nil)
  }

  // a match at the start of a word reads as the thing looked for: one
  // inside a word follows ("light" finds Highlights again, after Lightness)
  @Test func wordStartsRankFirst() {
    let entries = [
      Entry(id: "highlights#0", name: "Highlight reconstruction", settings: [Setting(name: "clip", label: "Clipping threshold")]),
      Entry(id: "toneeq#0", name: "Tone equalizer", settings: [Setting(name: "hl", label: "Highlights")]),
      Entry(id: "colorzones#0", name: "Color zones", settings: [Setting(name: "l", label: "Lightness")]),
      Entry(id: "shadhi#0", name: "Shadows and highlights", settings: [Setting(name: "x", label: "Soft light")]),
    ]
    #expect(InspectorSearch.results("light", in: entries).map(\.title) == [
      "Color zones › Lightness",
      "Shadows and highlights › Soft light",
      "Highlight reconstruction",
      "Shadows and highlights",
      "Tone equalizer › Highlights",
    ])
  }

  // within a fit: modules before settings, settings that apply before
  // hidden ones, then the list's order
  @Test func modulesThenShownSettingsThenHidden() {
    let entries = [
      Entry(id: "a#0", name: "Alpha", settings: [Setting(name: "h", label: "Bravo hidden", hidden: "Never.")]),
      Entry(id: "b#0", name: "Charlie", settings: [Setting(name: "s", label: "Bravo shown")]),
      Entry(id: "c#0", name: "Bravo", settings: [Setting(name: "z", label: "Zulu")]),
    ]
    #expect(InspectorSearch.results("bra", in: entries).map(\.title) == [
      "Bravo", "Charlie › Bravo shown", "Alpha › Bravo hidden",
    ])
  }

  // what leads (the Adjust panel) comes first within a fit, ahead of a
  // module's name: "Shadows" finds Adjust › Light › Shadows, then the
  // module setting (design-adjust.md 1)
  @Test func whatLeadsComesFirstWithinAFit() {
    let entries = [
      Entry(id: "shadhi#0", name: "Shadows and highlights", settings: [Setting(name: "shadows", label: "Shadows")]),
      Entry(id: "adjust.light", name: "Adjust › Light", searchable: "Light",
            settings: [Setting(name: "shadows", label: "Shadows")], leads: true),
    ]
    #expect(InspectorSearch.results("shadows", in: entries).map(\.title) == [
      "Adjust › Light › Shadows", "Shadows and highlights", "Shadows and highlights › Shadows",
    ])
    // a better fit still wins: a word start over a match inside a word
    let lighting = Entry(id: "l#0", name: "Lighting", settings: [Setting(name: "x", label: "X")])
    let adjust = Entry(id: "adjust.light", name: "Adjust › Light", searchable: "Light",
                       settings: [Setting(name: "highlights", label: "Highlights")], leads: true)
    #expect(InspectorSearch.results("light", in: [lighting, adjust]).map(\.title) == [
      "Adjust › Light", "Lighting", "Adjust › Light › Highlights",
    ])
  }

  // what is shown comes before what is hidden, even what leads and fits
  // better: Adjust's hidden Whites follows tone equalizer's, and a hidden
  // word start follows a shown match inside a word
  @Test func shownComesBeforeHidden() {
    let entries = [
      Entry(id: "adjust.light", name: "Adjust › Light", searchable: "Light",
            settings: [Setting(name: "whites", label: "Whites", hidden: "Needs a tone mapper.")], leads: true),
      Entry(id: "toneequal#0", name: "Tone equalizer", settings: [Setting(name: "whites", label: "Whites")]),
      Entry(id: "x#0", name: "X", settings: [Setting(name: "w", label: "Offwhites")]),
    ]
    #expect(InspectorSearch.results("whites", in: entries).map(\.title) == [
      "Tone equalizer › Whites", "X › Offwhites", "Adjust › Light › Whites",
    ])
  }

  // the arrows move a selection through the list, stopping at its ends
  @Test func theSelectionMovesAndStops() {
    let ids = ["a", "b", "c"]
    #expect(InspectorSearch.move(nil, by: 1, in: ids) == "a")
    #expect(InspectorSearch.move(nil, by: -1, in: ids) == "c")
    #expect(InspectorSearch.move("a", by: 1, in: ids) == "b")
    #expect(InspectorSearch.move("c", by: 1, in: ids) == "c")
    #expect(InspectorSearch.move("a", by: -1, in: ids) == "a")
    #expect(InspectorSearch.move("gone", by: 1, in: ids) == "a")
    #expect(InspectorSearch.move(nil, by: 1, in: []) == nil)
  }

  @Test func settingsAlikeAreToldApartByTheirParams() {
    let entry = InspectorSearch.Entry(id: "splittoning#0", name: "Split-toning", settings: [
      .init(name: "shadow_hue", label: "Hue"), .init(name: "shadow_saturation", label: "Saturation"),
      .init(name: "highlight_hue", label: "Hue"), .init(name: "highlight_saturation", label: "Saturation"),
      .init(name: "balance", label: "Balance"),
    ])
    let titles = InspectorSearch.results("satur", in: [entry]).map(\.title)
    #expect(titles == ["Split-toning › Saturation (shadow)", "Split-toning › Saturation (highlight)"])
    // the words told apart are searched too
    #expect(InspectorSearch.results("highlight", in: [entry]).map(\.setting) == ["highlight_hue", "highlight_saturation"])
    #expect(InspectorSearch.results("bal", in: [entry]).map(\.title) == ["Split-toning › Balance"])
    let cb = [InspectorSearch.Setting(name: "saturation_midtones", label: "Mid-tones"),
              .init(name: "chroma_midtones", label: "Mid-tones")]
    #expect(InspectorSearch.distinctLabels(cb) == ["Mid-tones (saturation)", "Mid-tones (chroma)"])
    let hues = [InspectorSearch.Setting(name: "shadows_H", label: "Hue"), .init(name: "global_H", label: "Hue")]
    #expect(InspectorSearch.distinctLabels(hues) == ["Hue (shadows)", "Hue (global)"])
  }
}
