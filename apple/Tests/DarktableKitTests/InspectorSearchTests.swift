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
