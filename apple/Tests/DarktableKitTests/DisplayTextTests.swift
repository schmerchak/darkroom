import Testing
@testable import DarktableKit

struct DisplayTextTests {
  @Test func capitalizesOnlyTheFirstLetter() {
    #expect(DisplayText.sentence("color calibration") == "Color calibration")
    #expect(DisplayText.sentence("shadows and highlights") == "Shadows and highlights")
    #expect(DisplayText.sentence("manual") == "Manual")
  }

  @Test func keepsDarktablesOwnCapitals() {
    #expect(DisplayText.sentence("AgX") == "AgX")
    #expect(DisplayText.sentence("LUT 3D") == "LUT 3D")
    // a first word with capitals of its own is a name: darktable's profiles
    #expect(DisplayText.sentence("sRGB (web-safe)") == "sRGB (web-safe)")
    #expect(DisplayText.sentence("linear Rec709 RGB") == "Linear Rec709 RGB")
  }

  @Test func writesAcronymsInCapitals() {
    #expect(DisplayText.sentence("rgb curve") == "RGB curve")
    #expect(DisplayText.sentence("color balance rgb") == "Color balance RGB")
    #expect(DisplayText.sentence("target in ev") == "Target in EV")
    #expect(DisplayText.sentence("srgb") == "sRGB")
  }

  @Test func leavesWordsThatContainAnAcronymAlone() {
    #expect(DisplayText.sentence("label") == "Label")
    #expect(DisplayText.sentence("level") == "Level")
  }

  @Test func handlesPunctuationAndEmptyText() {
    #expect(DisplayText.sentence("raw black/white point") == "Raw black/white point")
    #expect(DisplayText.sentence("split-toning") == "Split-toning")
    #expect(DisplayText.sentence("") == "")
  }
}
