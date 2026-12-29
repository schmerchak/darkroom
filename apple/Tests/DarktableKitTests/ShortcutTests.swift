import Foundation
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
    let flags = [PhotoFlag.none, .pick, .reject].map(\.shortcut)
    // these are no menu item's: a view takes them while it has a use for them
    let inViews: [Shortcut] = [.openPhoto, .showInterface, .removePoint] + Shortcut.moveCrop + Shortcut.moveCropFar
    let views = Set(inViews.map(\.name))
    let ordinary = ShortcutGroup.all.flatMap(\.rows).flatMap(\.shortcuts)
      .filter { $0.name != Shortcut.swapCrop.name && !flags.contains($0) && !views.contains($0.name) }
    #expect(Set(ordinary + flags).count == ordinary.count + flags.count)
    // in crop mode Reject gives its key up
    #expect(Shortcut.swapCrop == PhotoFlag.reject.shortcut && !ordinary.contains(.swapCrop))
  }

  // each is in Shortcut.swift by name, and in Help > Keyboard Shortcuts
  @Test func theListHasEveryOne() throws {
    let source = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../Sources/DarktableKit/Shortcut.swift"), encoding: .utf8)
    let named = source.matches(of: /static let (\w+)(?: = Shortcut\(|: \[Shortcut\] = )/).map { String($0.output.1) }
    let list = try #require(source.range(of: "static let all: [ShortcutGroup]"))
    let listed = Set(source[list.upperBound...].matches(of: /\.(\w+)/).map { String($0.output.1) })
    #expect(named.count > 30)
    #expect(named.filter { !listed.contains($0) } == [])

    let rows = ShortcutGroup.all.flatMap(\.rows)
    #expect(rows.allSatisfy { !$0.name.isEmpty && !$0.keys.isEmpty })
    #expect(Set(rows.map(\.name)).count == rows.count)
    let all = Set(rows.flatMap(\.shortcuts))
    #expect(all.isSuperset(of: InspectorMode.allCases.map(\.shortcut) + [PhotoFlag.none, .pick, .reject].map(\.shortcut)))
    #expect(all.isSuperset(of: PhotoMarks.ratings.map(PhotoMarks.shortcut) + Orientation.Turn.allCases.compactMap(\.shortcut)))
    #expect(rows.first { $0.name == "Rate" }?.keys == "0 to 5")
    func keys(_ shortcut: Shortcut?) -> String? { rows.first { $0.name == shortcut?.name }?.keys }
    let single: [Shortcut] = [.previousPhoto, .photoBelow, .openPhoto, .gridPageUp, .removePoint]
    #expect(single.map(keys) == ["←", "↓", "Return", "Page Up", "⌫"])
    #expect(keys(Shortcut.extendSelection.first) == "⇧ Arrow Keys or ⌘ Arrow Keys")
    #expect(keys(Shortcut.moveCrop.first) == "Arrow Keys" && keys(Shortcut.moveCropFar.first) == "⇧ Arrow Keys")
  }
}
