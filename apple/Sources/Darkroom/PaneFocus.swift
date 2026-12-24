import AppKit

/// what of the inspector's panes is out of sight refuses the focus: the
/// controls of the panes that wait beside the window, and the module list
/// under another pane. they were still Tab's stops and the SwiftUI focus went
/// there (the angle field, Straighten, the rotate and flip buttons). disabled
/// instead, the panes redrew their controls each time they came and went,
/// 54-64 ms (F76), and the list reloaded every row, 60-110 ms at crop mode's
/// entry and Done. AppKit's views, found by where they are: the panes are the
/// only content laid out beside the window (the crop prompt below it is
/// disabled), and the list the only table at the right (the sidebar's is at
/// the left)
@MainActor
final class PaneFocus {
  /// the controls taken out, to be put back as they were
  private let refusing = NSHashTable<NSControl>.weakObjects()
  /// the window's focus, watched since the first look
  private var watch: NSKeyValueObservation?
  private weak var watched: NSWindow?
  /// the focus is being passed on
  private var passing = false

  /// takes out what is out of sight, and puts back what is in it
  func update(modulesCovered: Bool, in window: NSWindow?) {
    guard let window, let content = window.contentView else { return }
    if window !== watched { watchFocus(in: window) }
    // the focus left in a pane as it went aside, or that went there, goes
    // back to the window, where it is when no field has it
    let focus = Self.focused(in: window)
    func refuses(_ control: NSControl) -> Bool {
      guard control is NSTableView else { return Self.outOfSight(control, in: window) }
      return modulesCovered && control.convert(control.bounds, to: nil).midX > content.bounds.midX
    }
    for control in refusing.allObjects where !refuses(control) {
      control.refusesFirstResponder = false
      refusing.remove(control)
    }
    var stack = [content]
    while let view = stack.popLast() {
      if let control = view as? NSControl, !control.refusesFirstResponder, refuses(control) {
        control.refusesFirstResponder = true
        refusing.add(control)
      }
      // a list's rows are many, and never aside
      if !(view is NSTableView) { stack.append(contentsOf: view.subviews) }
    }
    if let focus, Self.outOfSight(focus, in: window) { window.makeFirstResponder(nil) }
  }

  /// the search field is not the pane's: Edit > Find gives it the focus as
  /// a hidden inspector starts to slide in, still beside the window
  private static func outOfSight(_ view: NSView, in window: NSWindow) -> Bool {
    guard !(view is PanelSearchField), let content = window.contentView else { return false }
    return isAside(view, in: content)
  }

  /// beside the window, as the panes wait (Aside). above or below it is a
  /// control scrolled out of view: that takes the focus, and the scroll
  /// view brings it back
  private static func isAside(_ view: NSView, in content: NSView) -> Bool {
    let r = view.convert(view.bounds, to: nil)
    return r.minX >= content.bounds.maxX || r.maxX <= content.bounds.minX
  }

  /// the panes' SwiftUI controls (the aspect menu, the angle slider) take
  /// the focus through views SwiftUI makes as Tab goes (KeyViewProxy),
  /// which refuse nothing: Tab reached them beside the window. one that
  /// takes it while its pane is away passes it on, the way Tab went.
  /// disabling those controls instead cost entry and Done ~10 ms each
  private func watchFocus(in window: NSWindow) {
    watched = window
    watch = window.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
      MainActor.assumeIsolated { self?.focusChanged(in: window) }
    }
  }

  private func focusChanged(in window: NSWindow) {
    guard !passing, let view = Self.focused(in: window), Self.outOfSight(view, in: window) else { return }
    passing = true
    let back = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
    // not from inside the change of focus
    DispatchQueue.main.async { [self] in pass(in: window, back: back, left: 60) }
  }

  /// through the controls out of sight, about 1.5 ms each: as many as fit
  /// between two frames, then the rest. one at a time, the focus was out of
  /// sight long enough for the next Tab to start from there. `left` bounds
  /// it, in case nothing in sight takes the focus
  private func pass(in window: NSWindow, back: Bool, left: Int) {
    let start = ContinuousClock.now
    var left = left
    while let view = Self.focused(in: window), Self.outOfSight(view, in: window) {
      guard left > 0 else { window.makeFirstResponder(nil); break }
      guard ContinuousClock.now - start < .milliseconds(4) else {
        DispatchQueue.main.async { [self] in pass(in: window, back: back, left: left) }
        return
      }
      left -= 1
      if back { window.selectKeyView(preceding: view) } else { window.selectKeyView(following: view) }
    }
    passing = false
  }

  /// the view with the focus, or the field whose editor has it
  private static func focused(in window: NSWindow) -> NSView? {
    let view = window.firstResponder as? NSView
    if let editor = view as? NSTextView, editor.isFieldEditor { return editor.delegate as? NSView }
    return view
  }
}
