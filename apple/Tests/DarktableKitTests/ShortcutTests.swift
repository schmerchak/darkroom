import Testing
@testable import DarktableKit

struct ShortcutTests {
  @Test func asAppleWritesThem() {
    #expect(Shortcut("d").title == "D")
    #expect(Shortcut("e", [.command, .shift, .option, .control]).title == "⌃⌥⇧⌘E")
    #expect([Shortcut.zoomToFit, .sidebar, .inspector, .hiddenSettings].map(\.title) == ["⌘0", "⌃⌘S", "⌥⌘I", "⇧⌘."])
    #expect([Shortcut.confirm, .cancel, .beforeAfter, .filmstrip].map(\.title) == ["Return", "Esc", "\\", "/"])
    #expect(Shortcut.trash.title == "⌘⌫")
  }

  @Test func atATooltipsEnd() {
    #expect(Shortcut.tooltip("Detail", .detail) == "Detail (D)")
    #expect(Shortcut.tooltip("Flip Vertical", Orientation.Turn.flipVertical.shortcut) == "Flip Vertical")
    #expect(Shortcut.tooltip("Rate the photo", PhotoMarks.shortcut(stars: 0), to: PhotoMarks.shortcut(stars: 5)) == "Rate the photo (0 to 5)")
  }

  // AppKit takes the first of two menu items with one key, and sounds the
  // alert if that one is off
  @Test func noTwoAreTheSame() {
    let ordinary: [Shortcut] = [
      .open, .export, .exportWithPreset, .find, .selectAll, .deselectAll, .trash, .zoomIn, .zoomOut, .zoomToFit, .actualSize, .beforeAfter, .clipping,
      .rawClipping, .grid, .detail, .sidebar, .filmstrip, .inspector, .interface, .hiddenSettings, .hiddenModules,
      .rotateLeft, .rotateRight, .resetAll, .duplicateModule, .nextCropOverlay, .confirm, .cancel,
    ] + InspectorMode.allCases.map(\.shortcut) + PhotoMarks.ratings.map(PhotoMarks.shortcut)
    let flags = [PhotoFlag.none, .pick, .reject].map(\.shortcut)
    #expect(Set(ordinary + flags).count == ordinary.count + flags.count)
    // in crop mode Reject gives its key up
    #expect(Shortcut.swapCrop == PhotoFlag.reject.shortcut && !ordinary.contains(.swapCrop))
  }
}
