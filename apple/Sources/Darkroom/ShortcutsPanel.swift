import AppKit
import DarktableKit
import SwiftUI

/// Help > Keyboard Shortcuts. a panel, not a scene: with a second scene
/// SwiftUI no longer quits as the window closes, and a panel never becomes
/// the main window. it has the keyboard once opened, so that Command-W and Esc
/// close it and not the window behind
@MainActor
enum ShortcutsPanel {
  private static var panel: NSPanel?

  static func show() {
    let panel = panel ?? make()
    self.panel = panel
    panel.makeKeyAndOrderFront(nil)
  }

  static func close() { panel?.close() }

  private static func make() -> NSPanel {
    let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    panel.title = "Keyboard Shortcuts"
    panel.identifier = .init("shortcuts")
    panel.contentViewController = NSHostingController(rootView: ShortcutsList())
    panel.setContentSize(NSSize(width: 360, height: 560))
    panel.isReleasedWhenClosed = false
    panel.isRestorable = false
    // over the window while its keys are tried
    panel.isFloatingPanel = true
    panel.center()
    return panel
  }
}

private struct ShortcutsList: View {
  var body: some View {
    Form {
      ForEach(ShortcutGroup.all, id: \.title) { group in
        Section(group.title) {
          ForEach(group.rows, id: \.name) { LabeledContent($0.name, value: $0.keys) }
        }
      }
    }
    .formStyle(.grouped)
    .frame(minWidth: 320, minHeight: 240)
  }
}
