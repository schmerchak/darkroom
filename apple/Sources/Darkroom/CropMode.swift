import DarktableKit
import SwiftUI

/// the window's toolbar. its items never change: SwiftUI rebuilt the
/// toolbar for an item that came or went, or changed its content, a
/// 15-25 ms stall on the main thread each time
struct WindowToolbar: ToolbarContent {
  let model: EditorModel

  var body: some ToolbarContent {
    // at the window's edge, whether the inspector is open or closed
    ToolbarSpacer(.flexible)
    ToolbarItem {
      ModeGroup(model: model)
    }
  }
}

/// the inspector's modes in the toolbar, the current one highlighted; its
/// button switches it off, to Preview. AppKit's control, which follows the
/// model by itself: SwiftUI has nothing to update as the mode changes
struct ModeGroup: NSViewRepresentable {
  let model: EditorModel

  func makeNSView(context: Context) -> ModeControl { ModeControl(model) }
  func updateNSView(_ control: ModeControl, context: Context) {}
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: ModeControl, context: Context) -> CGSize? {
    nsView.intrinsicContentSize
  }
}

final class ModeControl: NSSegmentedControl {
  private let model: EditorModel
  private static let modes = InspectorMode.allCases

  init(_ model: EditorModel) {
    self.model = model
    super.init(frame: .zero)
    segmentCount = Self.modes.count
    // each a switch of its own: the current one switches off
    trackingMode = .selectAny
    for (i, mode) in Self.modes.enumerated() {
      // the description is what VoiceOver reads
      setImage(NSImage(systemSymbolName: mode.symbol, accessibilityDescription: mode.title), forSegment: i)
      setToolTip(mode.title, forSegment: i)
    }
    setAccessibilityLabel("Inspector")
    target = self
    action = #selector(pressed)
    follow()
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  /// shows the model's mode, now and after each change to it
  private func follow() {
    withObservationTracking {
      let (mode, canCrop, any) = (model.chrome.shownMode, model.canCrop, !model.gridShown || model.gridHasSelection)
      for (i, m) in Self.modes.enumerated() {
        if isSelected(forSegment: i) != (m == mode) { setSelected(m == mode, forSegment: i) }
        let enabled = any && (m != .crop || canCrop)
        if isEnabled(forSegment: i) != enabled { setEnabled(enabled, forSegment: i) }
      }
    } onChange: { [weak self] in
      Task { @MainActor in self?.follow() }
    }
  }

  @objc private func pressed() {
    // the one that no longer agrees with the model was clicked
    guard let i = Self.modes.indices.first(where: { isSelected(forSegment: $0) != (Self.modes[$0] == model.chrome.shownMode) })
    else { return }
    model.press(Self.modes[i])
  }
}

/// crop mode's way out, over the bottom of the canvas as Lightroom's crop
/// tool has it and as PickPrompt is: Cancel takes back what the mode
/// changed, Done keeps it, with Esc and Return (design-adjust.md 4). on the
/// canvas rather than in the toolbar: changing the toolbar stalled the
/// main thread 15-25 ms, and the buttons stay with the interface hidden.
/// made once and kept, below the window and disabled outside crop mode:
/// made as the mode started, it cost each entry about 10 ms
struct CropPrompt: View {
  let model: EditorModel

  var body: some View {
    let shown = model.cropping && model.picking == nil
    HStack(spacing: 12) {
      Button("Cancel") { model.endCrop(done: false) }
        .keyboardShortcut(.cancelAction)
        .help("Leave crop mode, taking back its changes")
      Button("Done") { model.endCrop(done: true) }
        .keyboardShortcut(.defaultAction)
        .help("Leave crop mode, keeping its changes")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(OverlayBackground(), in: .rect(cornerRadius: 12))
    .environment(\.colorScheme, .dark)
    .padding(.bottom, 16)
    // the canvas fits the image above it, so it covers none of the box
    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { model.cropPromptHeight($0) }
    // disabled, its buttons leave Return and Esc to the window
    .disabled(!shown)
    .offset(y: shown ? 0 : Self.away)
    .animation(nil, value: shown)
    .accessibilityHidden(!shown)
  }

  /// far enough down to be out of the window
  private static let away: CGFloat = 400
}

/// the panes that wait beside the window, out of sight: their controls
/// refuse the focus. they were still Tab's stops and the SwiftUI focus
/// went there (the angle field, Straighten, the rotate and flip buttons).
/// a pane disabled instead redrew its controls each time it came and went,
/// 54-64 ms (F76). AppKit's views, found by where they are: the panes are
/// the only content laid out beside the window (the crop prompt
/// below it is disabled)
@MainActor
final class AwayPane {
  /// the controls taken out, to be put back as they were
  private let controls = NSHashTable<NSControl>.weakObjects()
  /// the window's focus, watched since the first look
  private var watch: NSKeyValueObservation?
  private weak var watched: NSWindow?
  /// the focus is being passed on
  private var passing = false

  /// takes out the controls out of sight, and puts back those in it
  func look(in window: NSWindow?) {
    guard let window, let content = window.contentView else { return }
    if window !== watched { watchFocus(in: window) }
    // the focus left in a pane as it went aside, or that went there, goes
    // back to the window, where it is when no field has it
    let focus = Self.focused(in: window)
    func inSight(_ view: NSView) -> Bool { !Self.isAside(view, in: content) }
    for control in controls.allObjects where inSight(control) {
      control.refusesFirstResponder = false
      controls.remove(control)
    }
    var stack = [content]
    while let view = stack.popLast() {
      // the module list is never aside, and its rows many
      if view is NSTableView { continue }
      if let control = view as? NSControl, !control.refusesFirstResponder, !(control is PanelSearchField),
         !inSight(control) {
        control.refusesFirstResponder = true
        controls.add(control)
      }
      stack.append(contentsOf: view.subviews)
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

/// crop mode's pane in place of the inspector's panel. both are always
/// there, with every control in them: the pane slides into view over the
/// panel, which stays where it is, all but transparent. the panel's field
/// and picker taken away resized its list and re-laid out every row
/// (40-60 ms); either one at opacity 0 had its AppKit controls taken out of
/// the window and put back when shown again, 40-60 ms more. the panel moved
/// out of view instead, its list dropped its rows when a module came or
/// went meanwhile (crop's own switch, on the first edit), and made every
/// one again on the way back: Done stalled 145-175 ms. the pane takes the
/// clicks over the panel. a modifier of its own, so that the mode changing
/// does not evaluate the panel's body again
struct CropPaneSwap: ViewModifier {
  let model: EditorModel
  let fill: InspectorFill

  func body(content: Content) -> some View {
    let shown = model.pane == .crop
    ZStack {
      content
        .opacity(shown ? 0.001 : 1)
        .animation(nil, value: shown)
        .accessibilityHidden(shown)
      CropPane(model: model, fill: fill)
        .modifier(ShownWhole(model: model, fill: fill, mode: .crop))
        .modifier(Aside(shown: shown))
    }
    .clipped()
  }
}

/// the module list taken out of the window's key view loop while another
/// pane covers it. all but transparent, it was still Tab's next stop from
/// the canvas or the pane. the panel disabled instead reloaded every row:
/// crop mode's entry and Done stalled 60-110 ms. the other panes have no
/// table of their own; the sidebar, at the left, has one
@MainActor
final class CoveredPanel {
  /// the tables taken out, to be put back as they were
  private let tables = NSHashTable<NSTableView>.weakObjects()

  func cover(_ covered: Bool, in window: NSWindow?) {
    if !covered {
      for table in tables.allObjects { table.refusesFirstResponder = false }
      tables.removeAllObjects()
      return
    }
    guard let content = window?.contentView else { return }
    // the rows' own views are not searched
    var stack = [content]
    while let view = stack.popLast() {
      if let table = view as? NSTableView {
        if !table.refusesFirstResponder, table.convert(table.bounds, to: nil).midX > content.bounds.midX {
          table.refusesFirstResponder = true
          tables.add(table)
        }
        continue
      }
      stack.append(contentsOf: view.subviews)
    }
  }
}

/// the inspector in crop mode: the crop's aspect, its angle, the image's
/// orientation and a reset, in place of Adjust and the modules (design-adjust.md 4),
/// set out as the panel's list sets out a group and its settings. a stack,
/// not a List: a List's rows were sized cold the first time the pane
/// slid in, a 70-100 ms stall
struct CropPane: View {
  let model: EditorModel
  let fill: InspectorFill

  var body: some View {
    ZStack {
      if fill.crop > 0 { pane(fill.crop) }
    }
    // a control let in out of sight is kept out of Tab's way too
    .onChange(of: [fill.crop, model.ashiftModule == nil ? 0 : 1]) { model.paneMoved() }
  }

  private func pane(_ shown: Int) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 8) {
        if let crop = model.cropModule {
          TitledPanel {
            // as Adjust's titles (DisclosureTitle), which are a slot tall
            Text("Crop")
              .font(.subheadline.bold())
              .frame(height: ModuleHeader.slotWidth)
          } content: {
            if shown > 1 { CropAspectControls(model: model, module: crop) }
            // rotation is ashift's: without the module, no angle
            if shown > 2, model.ashiftModule != nil { CropAngleControls(model: model) }
            if shown > 3 {
              LabeledContent("Rotate & Flip") { OrientationControls(model: model) }.readableLabel()
            }
          }
          // nothing to take back: dimmed, as a button with nothing to
          // do is (HIG, buttons)
          if shown > 4 {
            Button("Reset") { model.resetCrop() }
              .disabled(model.cropAtDefaults)
              .help("Take the crop, its aspect and its angle away; the orientation stays")
              .settingRowSize()
              .frame(maxWidth: .infinity, alignment: .trailing)
          }
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
