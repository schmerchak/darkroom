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
      setToolTip(Shortcut.tooltip(mode.title, mode.shortcut), forSegment: i)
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
        .keyboardShortcut(.cancel)
        .help("Leave crop mode, taking back its changes", .cancel)
      Button("Done") { model.endCrop(done: true) }
        .keyboardShortcut(.confirm)
        .help("Leave crop mode, keeping its changes", .confirm)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .overlayPanel()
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
    PaneStack {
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
  }
}
