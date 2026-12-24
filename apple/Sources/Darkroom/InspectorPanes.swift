import DarktableKit
import SwiftUI

/// what of the inspector's panes is in it so far. a launch starts in
/// Preview, and the inspector has nothing in it until a mode first shows
/// it: made along with the split view's expanding, the field and the
/// module list were 30 ms more of that frame (F88), and what is let into a
/// hidden inspector is all sized in the frame it is first shown. the
/// mode's own pane goes in first, a piece a frame, then the others, so
/// that switching to them finds them made. none of it is seen: a pane shows
/// once it is whole (`ready`), and a skeleton until then. then they stay, and
/// take on each photo in place
@MainActor @Observable
final class InspectorFill {
  /// the search field, and the panes around it
  private(set) var field = false
  /// Adjust's histogram
  private(set) var histogram = false
  /// the module list, then the groups' headers: its first rows are sized
  /// cold, about twice as slow as later
  private(set) var list = false
  private(set) var sized = false
  /// the module rows let in so far
  private(set) var modules = 0
  /// Adjust's
  private(set) var adjust = 0
  /// the crop pane's pieces: its scroll view, then its rows
  private(set) var crop = 0
  private static let cropPieces = 5
  /// the Info pane's panels let in so far
  private(set) var info = 0
  /// the panes that have all their rows
  private(set) var ready: Set<InspectorMode> = []

  /// rows the list sizes in one frame, about 7 ms each
  private static let rowsPerFrame = 2

  /// as at a launch. another photo while the inspector is hidden: its rows
  /// followed out of sight, about 40 ms in each switch's frames. emptying it
  /// takes 75 ms once, a piece a frame no less
  func empty() {
    guard field else { return }
    (field, histogram, list, sized) = (false, false, false, false)
    emptyPanes()
  }

  private func emptyPanes() {
    (modules, adjust, crop, info) = (0, 0, 0, 0)
    ready = []
  }

  /// lets in what is missing, the shown pane's first. ends early when the
  /// task does: the pane changes, the inspector hides or an image opens
  func run(_ model: EditorModel, shown: Bool) async {
    // a photo that could not be opened took the rows out
    if model.modules.isEmpty { emptyPanes() }
    guard shown else { return }
    if model.pane == .crop { await fillCrop(model) }
    if model.pane == .info { await fillInfo(model) }
    if !field, await frame() { field = true }
    if model.pane != .modules {
      if !histogram, await frame() { histogram = true }
      await fillAdjust(model)
    }
    await fillModules(model)
    if !histogram, await frame() { histogram = true }
    await fillAdjust(model)
    await fillCrop(model)
    await fillInfo(model)
  }

  /// the next frame, unless the task has ended
  private func frame() async -> Bool {
    try? await Task.sleep(for: .milliseconds(16))
    return !Task.isCancelled
  }

  /// a frame after its last rows, which come in unseen
  private func finish(_ pane: InspectorMode, _ model: EditorModel) async {
    guard !ready.contains(pane), !model.modules.isEmpty, await frame() else { return }
    ready.insert(pane)
    model.paneMoved()
  }

  private func fillAdjust(_ model: EditorModel) async {
    // film's rows depend on its data
    while adjust < .max, model.readsFilm, await frame() {}
    // not before an image is open: with none there is nothing to let in,
    // and the first image's rows would all go in at once
    while !Task.isCancelled, adjust < .max, !model.modules.isEmpty {
      let showHidden = UserDefaults.standard.bool(forKey: HiddenSettings.key)
      let rows = model.inspector.adjust(model, showHidden: showHidden, live: false).map(\.rows).reduce(0, +)
      guard adjust < rows else { adjust = .max; break }
      guard await frame() else { return }
      guard model.hasImage else { continue }
      adjust += 1
    }
    if adjust == .max, histogram { await finish(.adjust, model) }
  }

  private func fillModules(_ model: EditorModel) async {
    if !list, await frame() { list = true }
    let first = !sized
    if first, await frame() { sized = true }
    while modules < .max, model.readsFilm, await frame() {}
    while !Task.isCancelled, modules < .max, !model.modules.isEmpty {
      let defaults = UserDefaults.standard
      let visible = model.inspector.visible(model, showHidden: defaults.bool(forKey: HiddenSettings.key),
                                            showHiddenModules: defaults.bool(forKey: HiddenModules.showKey))
      // modules made, shown or opened later go in at once
      guard modules < ModuleList.rows(visible, model.inspector).reduce(0, +) else { modules = .max; break }
      guard await frame() else { return }
      // the launch's image is not on the canvas yet: rows let in while it
      // renders stalled the main thread 25-70 ms a frame, and its first
      // frame came about 100 ms later. later opens keep the last image's
      // until theirs comes, and fill at once
      guard model.hasImage else { continue }
      modules += first ? 1 : Self.rowsPerFrame
    }
    if modules == .max { await finish(.modules, model) }
  }

  private func fillCrop(_ model: EditorModel) async {
    while crop < Self.cropPieces, model.cropModule != nil, await frame() { crop += 1 }
    if crop == Self.cropPieces { await finish(.crop, model) }
  }

  private func fillInfo(_ model: EditorModel) async {
    while info < InfoPane.pieces, model.imageOpen, await frame() { info += 1 }
    if info == InfoPane.pieces { await finish(.info, model) }
  }
}

/// runs the fill. a modifier of its own, as the others here: the mode
/// changing evaluates it alone, and not the panel
struct FillsPanes: ViewModifier {
  let model: EditorModel
  let fill: InspectorFill

  func body(content: Content) -> some View {
    content.task(id: [model.opened, model.inspectorPresented ? 1 : 0, InspectorMode.allCases.firstIndex(of: model.pane)!,
                      model.modules.isEmpty ? 0 : 1]) {
      await fill.run(model, shown: model.inspectorPresented)
    }
    .onChange(of: model.photo) { if !model.inspectorPresented { fill.empty() } }
  }
}

/// negadoctor's picked areas show on the canvas while it is open
struct ShowsPickedAreas: ViewModifier {
  let model: EditorModel

  func body(content: Content) -> some View {
    content.onChange(of: open, initial: true) { model.showsPickedAreas = open }
  }

  private var open: Bool {
    guard model.inspectorPresented, model.pane == .modules,
          let m = model.firstInstance(of: "negadoctor"),
          model.inspector.expanded.contains(m.id) else { return false }
    return model.inspector.lists(m, in: model)
  }
}

/// a pane that waits beside the window, laid out as when it is shown:
/// moving it costs less than hiding it any other way (CropPaneSwap)
struct Aside: ViewModifier {
  let shown: Bool
  /// farther than an inspector is wide
  private static let away: CGFloat = 2000

  func body(content: Content) -> some View {
    content
      // takes the clicks over what is under it
      .background { Color.clear.contentShape(.rect) }
      .offset(x: shown ? 0 : Self.away)
      .animation(nil, value: shown)
      .readOut(shown)
  }
}

/// the Modules pane while another is over it: it stays where it is, all but
/// transparent, as the panel does under the crop pane
struct UnderPane: ViewModifier {
  let model: EditorModel

  func body(content: Content) -> some View {
    let shown = model.pane == .modules
    content
      .opacity(shown ? 1 : 0.001)
      .animation(nil, value: shown)
      .readOut(shown)
  }
}

/// a mode's pane over the module list
struct OverPane: ViewModifier {
  let model: EditorModel
  let mode: InspectorMode

  func body(content: Content) -> some View {
    content.modifier(Aside(shown: model.pane == mode))
  }
}

/// a pane's panels, one under the other, set out as the module list sets out
/// its rows
struct PaneStack<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: PanelStyle.gap) { content }
        .padding(.horizontal, PanelStyle.margin)
        .padding(.vertical, PanelStyle.gap)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// the Adjust pane: the everyday edits (design-adjust.md 1). a stack set out
/// as the module list sets out its rows, not a List: beside the window a
/// List drops its rows when one comes or goes, and makes them all again
struct AdjustPane: View {
  let model: EditorModel
  let fill: InspectorFill
  let showHidden: Bool

  var body: some View {
    ScrollViewReader { proxy in
      PaneStack { if fill.adjust > 0 { rows } }
        .onChange(of: model.inspector.highlighted) { reveal(proxy) }
    }
    .onChange(of: fill.adjust) { model.paneMoved() }
  }

  private var rows: some View {
    let all = fill.adjust == .max ? [] : model.inspector.adjust(model, showHidden: showHidden, live: false).map(\.rows)
    let shown = ListBatches.shown(rows: all, allowed: fill.adjust)
    return AdjustRows(model: model, showHidden: showHidden, limit: shown.items < all.count ? shown.items : nil,
                      partial: shown.partial)
  }

  private func reveal(_ proxy: ScrollViewProxy) {
    let state = model.inspector
    guard let id = state.highlighted, let r = state.revealed, r.id == id,
          let target = Adjust.target(module: r.module, setting: r.setting) else { return }
    // white balance's and film's menus are drawn by controls of their own,
    // with no row id: their sub-group's header, a few rows up
    let own = target.control.map { $0.group == .whiteBalance || $0.ownControl } ?? true
    // once a sub-group that opens for it has its rows
    Task {
      try? await Task.sleep(for: .milliseconds(50))
      withAnimation { proxy.scrollTo(own ? r.module : id, anchor: own ? .top : .center) }
    }
  }
}
