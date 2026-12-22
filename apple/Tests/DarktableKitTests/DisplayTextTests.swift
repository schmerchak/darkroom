import Testing
@testable import DarktableKit

struct DisplayTextTests {
  @Test func capitalizesOnlyTheFirstLetter() {
    #expect(DisplayText.sentence("color calibration") == "Color calibration")
    #expect(DisplayText.sentence("shadows and highlights") == "Shadows and highlights")
    #expect(DisplayText.sentence("manual") == "Manual")
  }

  // a word starting with a digit is not where capitals go
  @Test func leavesOrdinalsAlone() {
    #expect(DisplayText.sentence("1st order") == "1st order")
    #expect(DisplayText.sentence("2nd order polynomial") == "2nd order polynomial")
    #expect(DisplayText.title("1st order") == "1st Order")
    #expect(DisplayText.sentence("order 3x3") == "Order 3x3")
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

  /// menu items, such as Edit > Undo's action names, are in title case
  @Test func titleCaseForMenus() {
    #expect(DisplayText.title("exposure") == "Exposure")
    #expect(DisplayText.title("color calibration") == "Color Calibration")
    #expect(DisplayText.title("color balance rgb") == "Color Balance RGB")
    #expect(DisplayText.title("rotate and perspective") == "Rotate and Perspective")
    #expect(DisplayText.title("AgX") == "AgX")
    #expect(DisplayText.title("negadoctor") == "Negadoctor")
    #expect(DisplayText.title("split-toning") == "Split-Toning")
    #expect(DisplayText.title("") == "")
  }
}
