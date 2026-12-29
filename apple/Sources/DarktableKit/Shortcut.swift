/// a key and what is held with it. each is named once here, for the menu item
/// that has it, for the tooltips of the buttons that do the same and for Help >
/// Keyboard Shortcuts
public struct Shortcut: Hashable, Sendable {
  public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let control = Modifiers(rawValue: 1), option = Modifiers(rawValue: 2)
    public static let shift = Modifiers(rawValue: 4), command = Modifiers(rawValue: 8)
  }
  public let key: Character
  public let modifiers: Modifiers
  /// what it does, as its menu item says
  public let name: String

  public init(_ key: Character, _ modifiers: Modifiers = [], name: String = "") {
    (self.key, self.modifiers, self.name) = (key, modifiers, name)
  }

  /// the same keys, whatever they do: X is Reject's or the crop's
  public static func == (a: Shortcut, b: Shortcut) -> Bool { a.key == b.key && a.modifiers == b.modifiers }
  public func hash(into hasher: inout Hasher) {
    hasher.combine(key)
    hasher.combine(modifiers)
  }

  /// as Apple writes it, the modifiers in its order
  public var title: String {
    let held: [(Modifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
    let names: [Character: String] = ["\r": "Return", "\u{1b}": "Esc", "\t": "Tab", " ": "Space", "\u{8}": "⌫"]
    return held.filter { modifiers.contains($0.0) }.map(\.1).joined() + (names[key] ?? key.uppercased())
  }

  /// what a button does, and its key if it has one now
  public static func tooltip(_ words: String, _ shortcut: Shortcut?) -> String {
    shortcut.map { "\(words) (\($0.title))" } ?? words
  }
  /// of a button for several, their keys one after the other
  public static func tooltip(_ words: String, _ first: Shortcut, to last: Shortcut) -> String {
    "\(words) (\(first.title) to \(last.title))"
  }
}

extension Shortcut {
  // files
  public static let open = Shortcut("o", .command, name: "Open…")
  /// as Photos exports
  public static let export = Shortcut("e", [.shift, .command], name: "Export…")
  public static let exportWithPreset = Shortcut("e", [.option, .shift, .command], name: "Export with Preset")
  public static let find = Shortcut("f", .command, name: "Find…")
  // the photos
  /// the system's own
  public static let selectAll = Shortcut("a", .command, name: "Select All")
  /// Lightroom's
  public static let deselectAll = Shortcut("d", .command, name: "Deselect All")
  /// Lightroom's, for both
  public static let copySettings = Shortcut("c", [.shift, .command], name: "Copy Edit Settings")
  public static let pasteSettings = Shortcut("v", [.shift, .command], name: "Paste Edit Settings")
  /// Finder's. the key as SwiftUI's KeyEquivalent.delete has it
  public static let trash = Shortcut("\u{8}", .command, name: PhotoRemoving.Kind.trash.title(1))
  /// Photos'
  public static let removeFromAlbum = Shortcut("\u{8}", name: PhotoAlbums.removeTitle(1))
  // the canvas
  public static let zoomIn = Shortcut("+", .command, name: "Zoom In")
  public static let zoomOut = Shortcut("-", .command, name: "Zoom Out")
  public static let zoomToFit = Shortcut("0", .command, name: "Zoom to Fit")
  public static let actualSize = Shortcut("1", .command, name: "Actual Size")
  public static let beforeAfter = Shortcut("\\", name: "Before/After")
  public static let clipping = Shortcut("j", name: "Show Clipping")
  public static let rawClipping = Shortcut("j", .shift, name: "Show Raw Clipping")
  // the window
  public static let grid = Shortcut("g", name: "Grid")
  public static let detail = Shortcut("d", name: "Detail")
  /// the system's own
  public static let sidebar = Shortcut("s", [.control, .command], name: "Show or Hide Sidebar")
  public static let filmstrip = Shortcut("/", name: "Show or Hide Filmstrip")
  public static let inspector = Shortcut("i", [.option, .command], name: "Show or Hide Inspector")
  public static let interface = Shortcut("f", name: "Show or Hide Interface")
  /// Finder's for its hidden files
  public static let hiddenSettings = Shortcut(".", [.shift, .command], name: "Show Hidden Settings")
  /// next to the one above; ⌘, is Settings
  public static let hiddenModules = Shortcut(",", [.shift, .command], name: "Show Hidden Modules")
  // the photo
  /// Preview's, for both
  public static let rotateLeft = Shortcut("l", .command, name: Orientation.Turn.rotateLeft.title)
  public static let rotateRight = Shortcut("r", .command, name: Orientation.Turn.rotateRight.title)
  /// Lightroom Classic's
  public static let resetAll = Shortcut("r", [.shift, .command], name: "Reset All Settings")
  /// ⌘D is Deselect All
  public static let duplicateModule = Shortcut("d", [.shift, .command], name: ModuleCommand.duplicate.title(nil, in: .menuBar))
  /// Lightroom's, for both. in crop mode only
  public static let nextCropOverlay = Shortcut("o", name: "Next Overlay")
  public static let swapCrop = Shortcut("x", name: "Swap Crop Orientation")
  // a prompt's or a sheet's buttons
  public static let confirm = Shortcut("\r", name: "Confirm")
  public static let cancel = Shortcut("\u{1b}", name: "Cancel")
}

extension InspectorMode {
  public var shortcut: Shortcut { Shortcut(key, name: title) }
}

extension PhotoFlag {
  public var shortcut: Shortcut { Shortcut(key, name: title) }
}

extension PhotoMarks {
  public static func shortcut(stars: Int) -> Shortcut { Shortcut(Character("\(stars)")) }
}

extension Orientation.Turn {
  public var shortcut: Shortcut? {
    switch self {
    case .rotateLeft: .rotateLeft
    case .rotateRight: .rotateRight
    case .flipHorizontal, .flipVertical: nil
    }
  }
}

/// Help > Keyboard Shortcuts
public struct ShortcutGroup: Sendable {
  public struct Row: Sendable {
    public let name: String
    public let shortcuts: [Shortcut]
    init(_ shortcut: Shortcut) { (name, shortcuts) = (shortcut.name, [shortcut]) }
    /// several in one, from the first to the last
    init(_ name: String, _ shortcuts: [Shortcut]) { (self.name, self.shortcuts) = (name, shortcuts) }

    public var keys: String {
      guard let first = shortcuts.first, let last = shortcuts.last else { return "" }
      return first == last ? first.title : "\(first.title) to \(last.title)"
    }
  }
  public let title: String
  public let rows: [Row]
  init(_ title: String, _ shortcuts: [Shortcut], _ more: [Row] = []) { (self.title, rows) = (title, shortcuts.map(Row.init) + more) }

  public static let all: [ShortcutGroup] = [
    ShortcutGroup("Files", [.open, .export, .exportWithPreset]),
    ShortcutGroup("Selected Photos", [.selectAll, .deselectAll, .copySettings, .pasteSettings, .removeFromAlbum, .trash]),
    ShortcutGroup("Flags and Ratings", [PhotoFlag.pick, .reject, .none].map(\.shortcut), [Row("Rate", PhotoMarks.ratings.map(PhotoMarks.shortcut))]),
    ShortcutGroup("Views", [.grid, .detail] + InspectorMode.allCases.map(\.shortcut) + [.sidebar, .filmstrip, .inspector, .interface]),
    ShortcutGroup("Zoom and Comparison", [.zoomIn, .zoomOut, .zoomToFit, .actualSize, .beforeAfter, .clipping, .rawClipping]),
    ShortcutGroup("Editing", [.rotateLeft, .rotateRight, .resetAll]),
    ShortcutGroup("Crop", [.nextCropOverlay, .swapCrop]),
    ShortcutGroup("Modules", [.find, .duplicateModule, .hiddenSettings, .hiddenModules]),
    ShortcutGroup("Dialogs and Prompts", [.confirm, .cancel]),
  ]
}
