/// a key and what is held with it. each is named once here, for the menu item
/// that has it and for the tooltips of the buttons that do the same
public struct Shortcut: Hashable, Sendable {
  public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let control = Modifiers(rawValue: 1), option = Modifiers(rawValue: 2)
    public static let shift = Modifiers(rawValue: 4), command = Modifiers(rawValue: 8)
  }
  public let key: Character
  public let modifiers: Modifiers

  public init(_ key: Character, _ modifiers: Modifiers = []) { (self.key, self.modifiers) = (key, modifiers) }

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
  public static let open = Shortcut("o", .command)
  /// as Photos exports
  public static let export = Shortcut("e", [.shift, .command])
  public static let exportWithPreset = Shortcut("e", [.option, .shift, .command])
  public static let find = Shortcut("f", .command)
  // the photos
  /// the system's own
  public static let selectAll = Shortcut("a", .command)
  /// Lightroom's
  public static let deselectAll = Shortcut("d", .command)
  /// Lightroom's, for both
  public static let copySettings = Shortcut("c", [.shift, .command])
  public static let pasteSettings = Shortcut("v", [.shift, .command])
  /// Finder's. the key as SwiftUI's KeyEquivalent.delete has it
  public static let trash = Shortcut("\u{8}", .command)
  /// Photos'
  public static let removeFromAlbum = Shortcut("\u{8}")
  // the canvas
  public static let zoomIn = Shortcut("+", .command)
  public static let zoomOut = Shortcut("-", .command)
  public static let zoomToFit = Shortcut("0", .command)
  public static let actualSize = Shortcut("1", .command)
  public static let beforeAfter = Shortcut("\\")
  public static let clipping = Shortcut("j")
  public static let rawClipping = Shortcut("j", .shift)
  // the window
  public static let grid = Shortcut("g")
  public static let detail = Shortcut("d")
  /// the system's own
  public static let sidebar = Shortcut("s", [.control, .command])
  public static let filmstrip = Shortcut("/")
  public static let inspector = Shortcut("i", [.option, .command])
  public static let interface = Shortcut("f")
  /// Finder's for its hidden files
  public static let hiddenSettings = Shortcut(".", [.shift, .command])
  /// next to the one above; ⌘, is Settings
  public static let hiddenModules = Shortcut(",", [.shift, .command])
  // the photo
  /// Preview's, for both
  public static let rotateLeft = Shortcut("l", .command)
  public static let rotateRight = Shortcut("r", .command)
  /// Lightroom Classic's
  public static let resetAll = Shortcut("r", [.shift, .command])
  /// ⌘D is Deselect All
  public static let duplicateModule = Shortcut("d", [.shift, .command])
  /// Lightroom's, for both. in crop mode only
  public static let nextCropOverlay = Shortcut("o")
  public static let swapCrop = Shortcut("x")
  // a prompt's or a sheet's buttons
  public static let confirm = Shortcut("\r")
  public static let cancel = Shortcut("\u{1b}")
}

extension InspectorMode {
  public var shortcut: Shortcut { Shortcut(key) }
}

extension PhotoFlag {
  public var shortcut: Shortcut { Shortcut(key) }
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
