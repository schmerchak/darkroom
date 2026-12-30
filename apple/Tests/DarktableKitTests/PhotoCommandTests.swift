import Testing
@testable import DarktableKit

struct PhotoCommandTests {
  let one = PhotoCommand.Subject(flags: [.none], inAlbum: false, canCopySettings: true, canPasteSettings: false, canExport: true, hasFile: true)

  @Test func onlyWhatApplies() {
    #expect(PhotoCommand.groups(for: one) == [[.pick, .reject, .rating, .label], [.addToAlbum, .copySettings], [.export, .showInFinder, .trash]])
    var other = one
    other.flags = [.pick]
    #expect(PhotoCommand.groups(for: other)[0] == [.reject, .unflag, .rating, .label])
    // several, and not all of them picked
    other.flags = [.pick, .none]
    #expect(PhotoCommand.groups(for: other)[0] == [.pick, .reject, .unflag, .rating, .label])
    other = PhotoCommand.Subject(flags: [.reject], inAlbum: true, canCopySettings: false, canPasteSettings: true, canExport: false, hasFile: false)
    #expect(PhotoCommand.groups(for: other) == [[.pick, .unflag, .rating, .label], [.addToAlbum, .removeFromAlbum, .pasteSettings], [.locate, .trash]])
    // each has a place of its own
    other.isOne = false
    #expect(PhotoCommand.groups(for: other).last == [.trash])
  }
}
