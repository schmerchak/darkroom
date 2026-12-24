import Testing
@testable import DarktableKit

struct QuitQuestionTests {
  @Test func onlyWhatQuittingWouldEndIsAskedAbout() throws {
    #expect(QuitQuestion(isExporting: false, card: nil) == nil)
    #expect(QuitQuestion(isExporting: false, card: nil, isImporting: true)?.message.contains("the import will be canceled") == true)
    let export = try #require(QuitQuestion(isExporting: true, card: nil))
    #expect(export.message == "An export is in progress. If you quit now, the export will be canceled.")
    let copy = try #require(QuitQuestion(isExporting: false, card: "EOS"))
    #expect(copy.message.contains("“EOS”") && copy.message.contains("only on the card") && !copy.message.contains("export"))
    let both = try #require(QuitQuestion(isExporting: true, card: "EOS"))
    #expect(both.message.contains(copy.message) && both.message.contains(export.message))
  }
}
