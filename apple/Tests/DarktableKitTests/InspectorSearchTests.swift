import Testing
@testable import DarktableKit

struct InspectorSearchTests {
  let rawprepare = [("crop_left", "Crop left"), ("crop_top", "Crop top"), ("white_point", "White point")]

  @Test func aSettingMatchExpandsAndShowsOnlyThatSetting() throws {
    let m = try #require(InspectorSearch.match("crop", module: "raw black/white point", settings: rawprepare))
    #expect(m.expands)
    #expect(m.shows("crop_left") && m.shows("crop_top"))
    #expect(!m.shows("white_point"))
    #expect(!m.showsEverything)
  }

  // a module found by its name stays collapsed, and shows all its settings
  // when opened
  @Test func aNameMatchStaysCollapsedWithEverySetting() throws {
    let m = try #require(InspectorSearch.match("raw black", module: "raw black/white point", settings: rawprepare))
    #expect(!m.expands)
    #expect(m.showsEverything)
    #expect(m.shows("white_point"))
  }

  @Test func aNameAndSettingMatchExpandsWithEverySetting() throws {
    let m = try #require(InspectorSearch.match("exp", module: "exposure",
                                               settings: [("exposure", "Exposure"), ("black", "Black level correction")]))
    #expect(m.expands)
    #expect(m.shows("black"))
  }

  @Test func caseIsIgnored() {
    #expect(InspectorSearch.match("CROP", module: "x", settings: rawprepare) != nil)
  }

  @Test func noMatchIsNil() {
    #expect(InspectorSearch.match("zzz", module: "exposure", settings: [("exposure", "Exposure")]) == nil)
  }

  // a module with nothing to show is not offered for its name
  @Test func aNameMatchNeedsSettings() {
    #expect(InspectorSearch.match("exp", module: "exposure", settings: [], nameCounts: false) == nil)
  }
}

struct InspectorSearchWordTests {
  @Test func findsWordStartsOnly() {
    #expect(InspectorSearch.atWordStart("or", in: "Orientation"))
    #expect(InspectorSearch.atWordStart("white", in: "raw black/white point"))
    #expect(InspectorSearch.atWordStart("black", in: "Black level correction"))
    #expect(!InspectorSearch.atWordStart("or", in: "Color"))
    #expect(!InspectorSearch.atWordStart("light", in: "Highlights"))
  }

  @Test func ignoresCaseAndAccents() {
    #expect(InspectorSearch.atWordStart("eclair", in: "Lumière Éclair"))
  }

  // each opened module inserts its settings' rows into the list, which
  // the main thread sizes: only the first few found open
  @Test func onlyTheFirstFewOpen() {
    let s = [("a", "Alpha")]
    var found = (0..<6).map { _ in InspectorSearch.match("al", module: "m", settings: s) }
    found.insert(InspectorSearch.match("m", module: "m", settings: s), at: 1)
    InspectorSearch.limitOpen(&found, active: Array(repeating: false, count: 7))
    #expect(found.map { $0?.expands } == [true, false, true, true, false, false, false])
    #expect(InspectorSearch.maxOpen == 3)
  }

  // what is in use, then what was found by name, open first; the list
  // keeps its order
  @Test func activeAndNamedModulesOpenFirst() {
    let s = [("exposure", "Film exposure")]
    var found = [InspectorSearch.match("exp", module: "spektrafilm", settings: s),
                 InspectorSearch.match("exp", module: "filmic", settings: s),
                 InspectorSearch.match("exp", module: "agx", settings: s),
                 InspectorSearch.match("exp", module: "exposure", settings: s),
                 InspectorSearch.match("exp", module: "sigmoid", settings: s)]
    InspectorSearch.limitOpen(&found, active: [false, true, false, true, true])
    #expect(found.map { $0?.expands } == [false, true, false, true, true])
    found = found.map { $0.map { InspectorSearch.match("exp", module: $0.byName ? "exposure" : "x", settings: s)! } }
    InspectorSearch.limitOpen(&found, active: [false, false, false, false, true])
    #expect(found.map { $0?.expands } == [true, false, false, true, true])
  }
}
