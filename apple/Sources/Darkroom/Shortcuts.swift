import DarktableKit
import SwiftUI

extension KeyboardShortcut {
  init(_ shortcut: Shortcut) {
    switch shortcut {
    // the default button's look comes with it
    case .confirm: self = .defaultAction
    case .cancel: self = .cancelAction
    default:
      let modifiers: [(Shortcut.Modifiers, SwiftUI.EventModifiers)] = [(.control, .control), (.option, .option), (.shift, .shift), (.command, .command)]
      self.init(KeyEquivalent(shortcut.key), modifiers: SwiftUI.EventModifiers(modifiers.filter { shortcut.modifiers.contains($0.0) }.map(\.1)))
    }
  }
}

extension View {
  func keyboardShortcut(_ shortcut: Shortcut?) -> some View { keyboardShortcut(shortcut.map { KeyboardShortcut($0) }) }

  /// a button's tooltip, which ends with the key that does the same. nil: none
  /// does, or not now
  func help(_ words: String, _ shortcut: Shortcut?) -> some View { help(Shortcut.tooltip(words, shortcut)) }
}

extension EditorModel {
  // X is one or the other's: of two menu items with one key AppKit takes the
  // first, even disabled, and sounds the alert
  var swapCropShortcut: Shortcut? { cropping ? .swapCrop : nil }
  func shortcut(for flag: PhotoFlag) -> Shortcut? { flag.shortcut == swapCropShortcut ? nil : flag.shortcut }

  /// the key shows the grid as it was last
  func shortcut(for style: PhotoGridLayout.Style) -> Shortcut? { gridStyle == style ? .grid : nil }
}
