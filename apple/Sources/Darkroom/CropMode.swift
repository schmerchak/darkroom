import DarktableKit
import SwiftUI

/// the window's toolbar. its items never change: SwiftUI rebuilt the
/// toolbar for an item that came or went, or changed its content, a
/// 15-25 ms stall on the main thread each time
struct WindowToolbar: ToolbarContent {
  let model: EditorModel

  var body: some ToolbarContent {
    ToolbarItem {
      Button("Open", systemImage: "folder") { model.importing = true }
        .help("Open an image")
    }
    // a group of its own (F85, user): an editing tool, not one of the
    // window's. a fixed spacer splits the shared glass capsule in two
    ToolbarSpacer(.fixed)
    // in crop mode as Image > Crop is: it leaves, keeping the crop
    ToolbarItem {
      Button("Crop", systemImage: "crop") { model.toggleCrop() }
        .disabled(!model.canCrop)
        .help("Crop the image")
    }
    // at the trailing edge, over the inspector it shows, as Apple's apps
    // place theirs
    ToolbarSpacer(.fixed)
    ToolbarItem {
      Button("Inspector", systemImage: "sidebar.trailing") { model.toggleInspector() }
        .help(model.inspectorPresented ? "Hide the inspector" : "Show the inspector")
    }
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
    .accessibilityHidden(!shown)
  }

  /// far enough down to be out of the window
  private static let away: CGFloat = 400
}

/// crop mode's pane while it waits beside the window, out of sight: its
/// controls refuse the focus. they were still Tab's stops and the
/// SwiftUI focus went there (the angle field, Straighten, the rotate and
/// flip buttons). the pane disabled instead redrew its controls on each
/// entry and Done, 54-64 ms (F76). AppKit's views, found by where they
/// are: the pane is the window's only content laid out beyond its edge
/// (the crop prompt below it is disabled)
@MainActor
final class AwayPane {
  /// the controls taken out, to be put back as they were
  private let controls = NSHashTable<NSControl>.weakObjects()
  private var isAway = false
  /// the window's focus, watched while the pane is away
  private var watch: NSKeyValueObservation?
  private weak var watched: NSWindow?
  /// steps on in a row, bounded in case nothing in sight takes the focus
  private var bounces = 0

  func away(_ away: Bool, in window: NSWindow?) {
    isAway = away
    if away, let window, window !== watched { watchFocus(in: window) }
    if !away {
      for control in controls.allObjects { control.refusesFirstResponder = false }
      controls.removeAllObjects()
      return
    }
    guard let window, let content = window.contentView else { return }
    // the focus left in the pane at Done, or that went there, goes back
    // to the window, where it is outside crop mode when no field has it
    var focus = window.firstResponder as? NSView
    if let editor = focus as? NSTextView, editor.isFieldEditor { focus = editor.delegate as? NSView }
    var stack = [content]
    while let view = stack.popLast() {
      // the inspector's list is in sight, and its rows many
      if view is NSTableView { continue }
      if let control = view as? NSControl, !control.refusesFirstResponder, !(control is PanelSearchField),
         !control.convert(control.bounds, to: nil).intersects(content.bounds) {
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
    return !view.convert(view.bounds, to: nil).intersects(content.bounds)
  }

  /// the pane's SwiftUI controls (its aspect menu, the angle slider) take
  /// the focus through views SwiftUI makes as Tab goes (KeyViewProxy),
  /// which refuse nothing: Tab reached them beside the window. one that
  /// takes it while the pane is away passes it on, the way Tab went.
  /// disabling those controls instead cost entry and Done ~10 ms each
  private func watchFocus(in window: NSWindow) {
    watched = window
    watch = window.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
      MainActor.assumeIsolated { self?.focusChanged(in: window) }
    }
  }

  private func focusChanged(in window: NSWindow) {
    guard isAway, var view = window.firstResponder as? NSView else { bounces = 0; return }
    if let editor = view as? NSTextView, editor.isFieldEditor, let owner = editor.delegate as? NSView { view = owner }
    guard Self.outOfSight(view, in: window) else { bounces = 0; return }
    bounces += 1
    let back = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
    // not from inside the change of focus
    DispatchQueue.main.async { [self] in
      guard window.firstResponder === view || (window.firstResponder as? NSTextView)?.delegate === view else { return }
      if bounces > 20 {
        bounces = 0
        window.makeFirstResponder(nil)
      } else if back {
        window.selectKeyView(preceding: view)
      } else {
        window.selectKeyView(following: view)
      }
    }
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
  /// the inspector's list has filled for the open image
  let listed: Bool

  func body(content: Content) -> some View {
    GeometryReader { proxy in
      let away = proxy.size.width + 100
      ZStack {
        content
          .opacity(model.cropping ? 0.001 : 1)
          .accessibilityHidden(model.cropping)
        CropPane(model: model, listed: listed)
          .background { Color.clear.contentShape(.rect) }
          .offset(x: model.cropping ? 0 : away)
          .accessibilityHidden(!model.cropping)
      }
    }
    .clipped()
    .onChange(of: model.cropping) { model.paneMoved() }
  }
}

/// the inspector's lists (its modules, a search's results) taken out of
/// the window's key view loop while the crop pane covers them. all but
/// transparent, the module list was still Tab's next stop from the canvas
/// or the pane. the panel disabled instead reloaded every row: crop mode's
/// entry and Done stalled 60-110 ms. the pane has no table of its own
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
        if !table.refusesFirstResponder {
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
  let listed: Bool
  /// what is let in so far: the scroll view, then its rows. they go in one
  /// a frame once the inspector's list has filled: made in the frame the
  /// modules arrived, they were sized along with the whole inspector,
  /// 25-55 ms more of the launch's worst stall, and going in while the list
  /// filled they added to its frames. they stay for later images
  @State private var shown = 0
  private static let steps = 5

  var body: some View {
    ZStack {
      // in crop mode before it is all in: everything at once
      if model.cropping || shown > 0 { pane(model.cropping ? Self.steps : shown) }
    }
    .task(id: listed && model.cropModule != nil) { await fill() }
    // a control let in out of sight is kept out of Tab's way too
    .onChange(of: [shown, model.ashiftModule == nil ? 0 : 1]) { model.paneMoved() }
  }

  private func pane(_ shown: Int) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 7) {
        Text("Crop")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.readableSecondary)
        if let crop = model.cropModule {
          VStack(alignment: .leading, spacing: 8) {
            if shown > 1 { CropAspectControls(model: model, module: crop) }
            // rotation is ashift's: without the module, no angle
            if shown > 2, model.ashiftModule != nil { CropAngleControls(model: model) }
            if shown > 3 { LabeledContent("Rotate & Flip") { OrientationControls(model: model) } }
            // nothing to take back: dimmed, as a button with nothing to
            // do is (HIG, buttons)
            if shown > 4 {
              Button("Reset") { model.resetCrop() }
                .disabled(model.cropAtDefaults)
                .help("Take the crop, its aspect and its angle away; the orientation stays")
            }
          }
          .readableLabel()
          .settingRowSize()
          // the list's rows sit 2 pt in from its section headers
          .padding(.leading, ModuleHeader.settingsIndent + 2)
          .padding(.trailing, 2)
        }
      }
      .padding(.horizontal, 14)
      .padding(.top, 12.5)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func fill() async {
    guard listed, model.cropModule != nil else { return }
    while shown < Self.steps {
      try? await Task.sleep(for: .milliseconds(16))
      guard !Task.isCancelled else { return }
      shown += 1
    }
  }
}
