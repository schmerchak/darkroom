import AppKit
import DarktableKit
import Observation
import SwiftUI

// one observable object per module and per field: an edit then redraws its
// own control, not the whole inspector, which at 120 Hz cost the main
// thread more than a frame per edit
@MainActor @Observable
final class ModuleState: Identifiable {
  /// as the engine last listed it: an instance's name and where it may
  /// move change, its number and settings do not
  var info: ModuleInfo
  var enabled: Bool
  let fields: [FieldState]
  /// the elements of short arrays, "name[index]": hand-made controls
  /// edit them
  let arrays: [FieldState]
  /// text params by name: colorout's ICC file name, for one
  var texts: [String: String]
  nonisolated let id: String
  /// how the inspector names the instance: "Exposure 2", or its name
  var label = InstanceNames.Label()
  /// how many instances its module has
  var instances = 1
  /// it has the module focus (EditorModel.focus). one flag per module: a
  /// focus change redraws the two headers it concerns, not every one
  var focused = false
  /// local contrast: each mode's settings as they were when it was left
  @ObservationIgnored var localContrast = LocalContrast.Memory()
  /// made the first time its section is drawn
  @ObservationIgnored private var sectionLayout: Derived<SectionLayout>?

  /// the scalars and arrays' elements by name: a curve's control reads
  /// more than a hundred of them on each drag
  @ObservationIgnored private let byName: [String: FieldState]

  init(_ info: ModuleInfo) {
    self.info = info
    id = info.id
    enabled = info.enabled
    fields = info.fields.map(FieldState.init)
    arrays = info.arrayFields.map(FieldState.init)
    texts = Dictionary(uniqueKeysWithValues: info.textFields.map { ($0.name, $0.value) })
    byName = Dictionary((fields + arrays).map { ($0.info.name, $0) }) { first, _ in first }
  }

  /// the same module of another photo. only what differs is set, so that
  /// only the controls that change redraw: made anew for each photo, every
  /// row of the inspector was too, about 50 ms at once. false if its settings
  /// are not the same ones
  func adopt(_ new: ModuleInfo) -> Bool {
    guard new.id == id, fields.elementsEqual(new.fields, by: { $0.info.name == $1.name && $0.info.kind == $1.kind }),
          arrays.elementsEqual(new.arrayFields, by: { $0.info.name == $1.name }) else { return false }
    if info != new { info = new }
    if enabled != new.enabled { enabled = new.enabled }
    for (field, f) in zip(fields + arrays, new.fields + new.arrayFields) {
      if field.info != f { field.info = f }
      if field.value != f.value { field.value = f.value }
      if field.slidFrom != nil { field.slidFrom = nil }
    }
    let texts = Dictionary(uniqueKeysWithValues: new.textFields.map { ($0.name, $0.value) })
    if self.texts != texts { self.texts = texts }
    if !startingValues.isEmpty { startingValues = [:] }
    localContrast = LocalContrast.Memory()
    return true
  }

  /// whether it is as the engine lists it for another photo
  func isAs(_ other: ModuleInfo) -> Bool {
    info == other && enabled == other.enabled && startingValues.isEmpty
      && zip(fields, other.fields).allSatisfy { $0.value == $1.value }
      && zip(arrays, other.arrayFields).allSatisfy { $0.value == $1.value }
      && other.textFields.allSatisfy { texts[$0.name] == $0.value }
  }

  /// its section, if it was drawn, along with the settings
  func refreshLayout() { sectionLayout?.refresh() }

  /// its name in title case, as Edit > Undo names its edits: "Exposure 2"
  /// for a second instance, or the name it was given
  var title: String { label.title(info.name) }
  /// as its header shows it, in sentence case
  var name: String { label.sentence(info.name) }

  /// every setting's value, by name
  var values: [String: Double] {
    Dictionary(uniqueKeysWithValues: fields.map { ($0.info.name, $0.value) })
  }

  /// a scalar or an array's element, by name
  func field(named name: String) -> FieldState? {
    byName[name]
  }

  /// what its section shows besides the values. the view that reads it
  /// first also watches what it was worked out from, that once: from its
  /// next update on, only the layout
  func layout(in model: EditorModel) -> SectionLayout {
    if let sectionLayout { return sectionLayout.value }
    let layout = Derived { [weak self, weak model] in
      guard let self, let model else { return SectionLayout() }
      return model.sectionLayout(of: self)
    }
    sectionLayout = layout
    return layout.value
  }

  /// the settings with a control: the scalars, and the arrays a hand-made
  /// control edits
  var editable: [FieldState] {
    fields + arrays.filter { Self.arrayControls.contains(arrayName(of: $0)) }
  }

  /// where the app starts a setting instead of at darktable's default:
  /// spektrafilm's film. reset goes back to these
  var startingValues: [String: Double] = [:]

  func startingValue(of field: FieldState) -> Double {
    startingValues[field.info.name] ?? field.info.defaultValue
  }

  var atDefaults: Bool {
    untouched || (editable.allSatisfy { $0.value == startingValue(of: $0) }
                  && info.textFields.allSatisfy { texts[$0.name] == $0.defaultValue })
  }

  /// every setting, those without a control too, at darktable's default
  var untouched: Bool {
    fields.allSatisfy { $0.value == $0.info.defaultValue }
      && arrays.allSatisfy { $0.value == $0.info.defaultValue }
      && info.textFields.allSatisfy { texts[$0.name] == $0.defaultValue }
  }

  /// settings the inspector has no control for yet
  var withoutControls: Int {
    let handled = Set(arrays.map(arrayName).filter(Self.arrayControls.contains))
    return info.otherFields - handled.count
      + info.textFields.filter { !Self.textControls.contains("\(info.op).\($0.name)") }.count
  }

  /// "op.name" of an element "name[index]"
  private func arrayName(of field: FieldState) -> String {
    "\(info.op).\(field.info.name.prefix { $0 != "[" })"
  }

  /// text params a hand-made control edits
  private static let textControls: Set<String> = ["colorout.filename", "colorin.filename", "colorin.filename_work"]
  /// arrays a hand-made control edits
  private static let arrayControls: Set<String> = [
    "negadoctor.Dmin", "negadoctor.wb_high", "negadoctor.wb_low",
    "tonecurve.tonecurve", "tonecurve.tonecurve_nodes", "tonecurve.tonecurve_type",
    "rgbcurve.curve_nodes", "rgbcurve.curve_num_nodes", "rgbcurve.curve_type",
  ]
}

@MainActor @Observable
final class FieldState: Identifiable {
  /// as the engine last described it: another photo's default differs
  fileprivate(set) var info: ParamField
  var value: Double
  /// what the value was when the slider drag under way began; nil while
  /// none is
  var slidFrom: Double?
  nonisolated let id: String

  init(_ info: ParamField) {
    self.info = info
    id = info.name
    value = info.value
  }

  /// what a control shows in place of what is stored
  convenience init(_ info: ParamField, showing value: Double) {
    self.init(info)
    self.value = value
  }
}

/// what a module's section shows apart from its settings' values: which
/// settings show and how, and whether the module is at its defaults. the
/// section reads this instead of the values, which only each control
/// reads: a section reading them was redrawn on each tick of a drag, and
/// with it the whole list (F73)
struct SectionLayout: Equatable {
  struct Row: Equatable {
    let name: String
    let visibility: ParamRules.Visibility
    /// a menu's choices, without and with hidden settings shown
    let choices: [ParamRules.MenuChoice]
    let allChoices: [ParamRules.MenuChoice]
    let label: String
    let display: FieldDisplay?
    let range: SliderRange?
  }

  /// every scalar, in the module's order
  var rows: [Row] = []
  var note: String?
  var atDefaults = true
}

extension EditorModel {
  func sectionLayout(of module: ModuleState) -> SectionLayout {
    let context = context(of: module), op = module.info.op
    let rows = ParamRules.fieldVisibility(in: context).map { field, visibility in
      let choices = ParamRules.choices(of: field, in: context, showHidden: true)
      let display = ParamRules.display(of: field, op: op, values: context.values)
      return SectionLayout.Row(
        name: field.name, visibility: visibility, choices: choices.filter { !$0.isHidden }, allChoices: choices,
        label: display?.label ?? ParamRules.label(of: field, op: op),
        display: display, range: SliderRange.of(field, op: op, display: display))
    }
    return SectionLayout(rows: rows, note: ParamRules.note(in: context), atDefaults: module.atDefaults)
  }

  /// what the module's rules work from, as it is now
  func context(of module: ModuleState) -> ParamRules.Context {
    ParamRules.Context(module.info, values: module.values, image: image, pipe: pipe,
                       others: others(consultedBy: module.info.op),
                       // the others' rules do not ask for it, and would watch it
                       film: module.info.op == "spektrafilm" ? film : nil)
  }
}

/// what the inspector shows: its search and which modules are open. the
/// model's, not the view's, so that the automation channel works the
/// search the way typing in it and picking a result do
@MainActor @Observable
final class InspectorState {
  /// the module list's scrolling
  let scrollPause = ScrollPause()
  /// the search field's text
  var filter = "" {
    didSet { if filter != oldValue { selection = nil } }
  }
  var expanded: Set<String> = ["exposure#0"]
  /// the search result picked with the arrow keys
  var selection: String?
  /// modules opened from the search, listed even if hidden or none of their
  /// settings applies, and retired ones switched off here, which would go
  /// from under the pointer: until another image opens
  var pinned: Set<String> = []
  /// the setting opened from the search last, by result id: shown even
  /// while hidden, and highlighted for a moment
  var revealed: InspectorSearch.Result?
  var highlighted: String?
  /// the ops hidden from the list (HiddenModules), kept in the user's
  /// defaults
  private(set) var hiddenOps = HiddenModules.load()

  /// the favorite ops, in the user's order (Favorites)
  private(set) var favorites = Favorites.load(usedBefore: InspectorState.usedBefore)
  /// whether the app ran before this launch, read as the app delegate
  /// makes the model, before this run has written any default
  private static let usedBefore = Favorites.usedBefore(
    UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? ""))
  /// the Image Pipeline group's open state as the user left it, and their
  /// choice for this image while it had opened itself (PipelineSection)
  private(set) var pipelineStored = UserDefaults.standard.bool(forKey: PipelineSection.key)
  private(set) var pipelineOverride: Bool?
  /// the Favorites and Modules groups' open state as the user left them,
  /// and those a search result opened for this image (GroupSection)
  private(set) var sectionStored: [ModuleGroups.Group: Bool] = [
    .favorites: GroupSection.load(.favorites), .rest: GroupSection.load(.rest),
  ]
  private(set) var sectionOverride: [ModuleGroups.Group: Bool] = [:]
  /// Adjust's sub-groups' open state, as the user left them
  /// (AdjustSection)
  private(set) var adjustStored: [Adjust.Group: Bool] = Dictionary(
    uniqueKeysWithValues: Adjust.Group.allCases.map { ($0, AdjustSection.load($0)) })
  /// those a search result opened for this image, as the module groups'
  /// (sectionOverride)
  private(set) var adjustOverride: [Adjust.Group: Bool] = [:]

  /// whether one of Adjust's sub-groups is open
  func adjustOpen(_ group: Adjust.Group) -> Bool { adjustOverride[group] ?? adjustStored[group] ?? true }

  /// the user opens or closes a sub-group
  func setAdjustOpen(_ group: Adjust.Group, _ open: Bool) {
    adjustStored[group] = open
    adjustOverride[group] = nil
    AdjustSection.save(group, open: open)
  }

  /// the Adjust control opened from the search last: shown even while
  /// hidden, as a module's setting is (revealed)
  var revealedAdjust: Adjust.Control? {
    revealed.flatMap { Adjust.target(module: $0.module, setting: $0.setting)?.control }
  }

  /// Hide Module and Show Module: every instance of the module's op. a
  /// preference, not an edit, so no undo. a hidden module is no favorite
  func setHidden(_ op: String, _ hidden: Bool) {
    if hidden { hiddenOps.insert(op) } else { hiddenOps.remove(op) }
    HiddenModules.save(hiddenOps)
    if hidden, favorites.contains(op) { setFavorite(op, false) }
  }

  /// Add to Favorites and Remove from Favorites, by op. a hidden module
  /// added is shown again: a favorite is listed always
  func setFavorite(_ op: String, _ favorite: Bool) {
    favorites = favorite ? Favorites.adding(op, to: favorites) : Favorites.removing(op, from: favorites)
    Favorites.save(favorites)
    if favorite, hiddenOps.contains(op) { setHidden(op, false) }
  }

  /// a drag among the favorites' rows, `rows` each row's op
  func moveFavorites(rows: [String], from: IndexSet, to: Int) {
    favorites = Favorites.moving(favorites, rows: rows, from: from, to: to)
    Favorites.save(favorites)
  }

  /// a favorite moved to `index` in the favorites
  func moveFavorite(_ op: String, to index: Int) {
    favorites = Favorites.moving(op, to: index, in: favorites)
    Favorites.save(favorites)
  }

  /// another image opened: what the search opened goes, and the Image
  /// Pipeline group follows its own rule again
  func imageOpened() {
    pinned = []
    pipelineOverride = nil
    sectionOverride = [:]
    adjustOverride = [:]
  }

  /// whether the Favorites or Modules group is open
  func sectionOpen(_ group: ModuleGroups.Group) -> Bool {
    GroupSection.isOpen(stored: sectionStored[group] ?? true, override: sectionOverride[group])
  }

  /// the user opens or closes the Favorites or Modules group
  func setSectionOpen(_ group: ModuleGroups.Group, _ open: Bool) {
    sectionStored[group] = open
    sectionOverride[group] = nil
    GroupSection.save(group, open: open)
  }

  /// whether the Image Pipeline group is open, given whether one of its
  /// modules is modified
  func pipelineOpen(modified: Bool) -> Bool {
    PipelineSection.isOpen(stored: pipelineStored, modified: modified, override: pipelineOverride)
  }

  /// the user opens or closes the Image Pipeline group
  func setPipelineOpen(_ open: Bool, modified: Bool) {
    let t = PipelineSection.toggled(open: open, stored: pipelineStored, modified: modified)
    pipelineStored = t.stored
    pipelineOverride = t.override
    UserDefaults.standard.set(pipelineStored, forKey: PipelineSection.key)
  }

  var searching: Bool { !filter.isEmpty }

  /// leaves the search for a result: the mode that holds it comes, its
  /// module opens, scrolled to it, and the setting is highlighted for a
  /// moment
  func open(_ r: InspectorSearch.Result, in model: EditorModel) {
    filter = ""
    selection = nil
    // the search is done, by click or Return: keys go back to the
    // canvas's shortcuts
    model.window?.makeFirstResponder(nil)
    if let target = Adjust.target(module: r.module, setting: r.setting) {
      // the sub-group opens, for this image
      if !adjustOpen(target.group) { adjustOverride[target.group] = true }
    } else if let m = model.modules.first(where: { $0.id == r.module }) {
      pinned.insert(r.module)
      // a module in a closed group: the group opens
      switch ModuleGroups.group(op: m.info.op, enabled: m.enabled, canDisable: m.info.canDisable,
                                favorites: favorites) {
      case .pipeline: pipelineOverride = true
      case let group: if !sectionOpen(group) { sectionOverride[group] = true }
      }
    }
    if !r.module.hasPrefix("adjust.") { model.openModule(r.module) }
    model.reveal(.holding(module: r.module, setting: r.setting))
    revealed = r
    highlighted = r.id
    Task {
      try? await Task.sleep(for: .seconds(1.5))
      if highlighted == r.id { withAnimation(.easeOut(duration: 0.5)) { highlighted = nil } }
    }
  }

  /// the search's results for the text in the field now
  func results(in model: EditorModel, showHidden: Bool) -> [InspectorSearch.Result] {
    // hidden modules are found whether or not they are listed. Adjust's
    // controls first, as the panel is (design-adjust.md 1)
    guard searching else { return [] }
    return InspectorSearch.results(filter, in: adjustSearchEntries(model, showHidden: showHidden)
                                     + searchEntries(model, showHidden: showHidden))
  }

  /// the Adjust panel's controls as the search finds them, with why the
  /// hidden ones are, from the settings as they are now
  private func adjustSearchEntries(_ model: EditorModel, showHidden: Bool) -> [InspectorSearch.Entry] {
    guard !model.modules.isEmpty else { return [] }
    let modules = model.adjustModules(live: true)
    return Adjust.searchEntries(showHidden: showHidden) { model.adjustVisibility($0, in: modules) }
  }

  /// the list's three groups (ModuleGroups), each module the last applied
  /// on top, as the image reads from the output back. `showHidden`: hidden
  /// settings (F12); `showHiddenModules`: modules the user hid
  /// `candidates`: candidates(_:), if they are worked out already
  func groups(_ model: EditorModel, showHidden: Bool, showHiddenModules: Bool,
              candidates: [Candidate]? = nil) -> Listed {
    let candidates = candidates ?? Self.candidates(model)
    let items = candidates.map(item).filter { $0.isOffered(showHiddenSettings: showHidden) }
    let groups = ModuleGroups.partition(items, favorites: favorites, showHiddenModules: showHiddenModules)
    let modified = ModuleGroups.pipelineModified(items, favorites: favorites)
    return Listed(groups: groups, byID: Dictionary(uniqueKeysWithValues: candidates.map { ($0.module.id, $0.module) }),
                  favoritesOpen: sectionOpen(.favorites), restOpen: sectionOpen(.rest),
                  pipelineModified: modified, pipelineOpen: pipelineOpen(modified: modified))
  }

  func item(_ c: Candidate) -> ModuleGroups.Item {
    ModuleGroups.Item(id: c.module.id, op: c.op, enabled: c.enabled, canDisable: c.canDisable, modified: c.modified,
                      hidden: hiddenOps.contains(c.op), pinned: pinned.contains(c.module.id),
                      settingsShow: c.settingsShow, retired: c.retired)
  }

  /// a module the list may show, and what of it decides whether and where
  struct Candidate: Equatable {
    let module: ModuleState
    let op: String
    let enabled: Bool
    let canDisable: Bool
    /// told of the switchless modules only: reading every module's values
    /// would redraw the whole list on each edit
    let modified: Bool
    /// it has a setting that applies to the photo; one without is listed
    /// with Show Hidden Settings
    let settingsShow: Bool
    let retired: Bool

    static func == (a: Candidate, b: Candidate) -> Bool {
      a.module === b.module && (a.enabled, a.canDisable, a.modified, a.settingsShow)
        == (b.enabled, b.canDisable, b.modified, b.settingsShow)
    }
  }

  /// top down, as listed
  static func candidates(_ model: EditorModel) -> [Candidate] {
    model.modules.reversed().compactMap { s in
      guard !s.info.hidden else { return nil }
      let shown = hasSettings(s.info, model, showHidden: false)
      guard shown || s.info.deprecated || hasSettings(s.info, model, showHidden: true) else { return nil }
      return Candidate(module: s, op: s.info.op, enabled: s.enabled, canDisable: s.info.canDisable,
                       modified: !s.info.canDisable && !s.atDefaults, settingsShow: shown,
                       retired: s.info.deprecated)
    }
  }

  /// the list's groups, with their modules
  struct Listed {
    let groups: ModuleGroups.Groups
    let byID: [String: ModuleState]
    let favoritesOpen: Bool
    let restOpen: Bool
    /// a module in the Image Pipeline group is modified: it opens itself
    let pipelineModified: Bool
    let pipelineOpen: Bool

    var favorites: [ModuleState] { groups.favorites.compactMap { byID[$0] } }
    var rest: [ModuleState] { groups.rest.compactMap { byID[$0] } }
    var pipeline: [ModuleState] { groups.pipeline.compactMap { byID[$0] } }
    /// top down, as listed: each group's only while it is open
    var modules: [ModuleState] {
      groups.ordered(favoritesOpen: favoritesOpen, restOpen: restOpen, pipelineOpen: pipelineOpen)
        .compactMap { byID[$0] }
    }
  }

  /// the modules listed, top down
  func visible(_ model: EditorModel, showHidden: Bool, showHiddenModules: Bool) -> [ModuleState] {
    groups(model, showHidden: showHidden, showHiddenModules: showHiddenModules).modules
  }

  /// every module the search looks in, in the list's order, with the
  /// settings it shows and why those that do not apply are hidden
  private func searchEntries(_ model: EditorModel, showHidden: Bool) -> [InspectorSearch.Entry] {
    model.modules.reversed().compactMap { s in
      let m = s.info
      guard !m.hidden, !m.deprecated || s.enabled || pinned.contains(s.id) else { return nil }
      // the live values: a hidden setting's reason follows the edits
      let values = s.values
      let settings = Self.controlled(m, model, values: values).map { field, visibility in
        var why: String?
        if case .hidden(let reason) = visibility { why = reason }
        return InspectorSearch.Setting(name: field.name, label: ParamRules.label(of: field, op: m.op, values: values),
                                       hidden: why)
      }
      return InspectorSearch.Entry(id: s.id, name: s.name, searchable: s.label.searchable(m.name),
                                   settings: settings, nameCounts: m.deprecated || Self.hasSettings(m, model, showHidden: showHidden),
                                   hidden: hiddenOps.contains(m.op) ? HiddenModules.reason : nil)
    }
  }

  /// spektrafilm's film menus and data status, white balance's menu and
  /// sliders, and orientation's buttons are controls of their own
  static func hasSettings(_ m: ModuleInfo, _ model: EditorModel, showHidden: Bool) -> Bool {
    m.otherFields > 0 || !m.textFields.isEmpty || m.op == "spektrafilm" || m.op == "temperature"
      || m.op == "flip"
      || controlled(m, model).contains { showHidden || $0.visibility == .shown }
  }

  // the settings with a control, by default from the values the image
  // opened with: reading the live ones here would redraw the whole list on
  // every edit. no rule yet hides all of a module's settings by value,
  // only by image or for good
  private static func controlled(_ m: ModuleInfo, _ model: EditorModel, values: [String: Double]? = nil)
    -> [(field: ParamField, visibility: ParamRules.Visibility)] {
    // the others are for a note and a menu's choices: what is shown does
    // not depend on them, and reading them would watch their settings
    let context = ParamRules.Context(m, values: values ?? m.values, image: model.image, pipe: model.pipe,
                                     others: [:], film: model.film)
    return ParamRules.fieldVisibility(in: context)
      .filter { $0.visibility != .never }
  }
}

/// the inspector, as the window's split view has it: only the model, so
/// that the inspector coming and going finds nothing changed in it.
/// evaluated again as it slid, it made the module list compare every row,
/// about 15 ms
struct InspectorRoot: View {
  let model: EditorModel
  var body: some View { ModuleInspector(model: model).environment(\.heldControls, model.controls) }
}

/// the inspector: the modules' pane, with its search field, and those of
/// the other modes over it
struct ModuleInspector: View {
  @Bindable var model: EditorModel
  @AppStorage(HiddenSettings.key) private var showHidden = false
  @State private var fill = InspectorFill()

  private var state: InspectorState { model.inspector }
  private var searching: Bool { state.searching }

  var body: some View {
    let results = state.results(in: model, showHidden: showHidden)
    // over a clear color, which fills the inspector: asked what size they
    // would like, the panes laid themselves out each time it slid
    Color.clear.overlay {
      ZStack {
        if fill.field { panel(results) }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .modifier(CropPaneSwap(model: model, fill: fill))
      .overlay(alignment: .top) { PaneSkeleton(model: model, fill: fill) }
    }
    .modifier(FillsPanes(model: model, fill: fill))
    .modifier(ShowsPickedAreas(model: model))
    .modifier(FocusFollowsList(model: model))
    .overlay {
      // in the readable colors: the system's own left the title at 3:1
      // and the search's description below 4.5:1
      if model.modules.isEmpty {
        if model.hold.shows(filled: false) == .nothing {
          ContentUnavailableView {
            Label { Text("No Image").foregroundStyle(.readableSecondary) } icon: {
              Image(systemName: "camera.aperture").foregroundStyle(.readableTertiary)
            }
          }
        }
      } else if searching && results.isEmpty && model.pane == .modules {
        ContentUnavailableView {
          Label { Text("No Results for “\(state.filter)”").foregroundStyle(.readableSecondary) } icon: {
            Image(systemName: "magnifyingglass").foregroundStyle(.readableTertiary)
          }
        } description: {
          Text("Check the spelling or try a new search.").foregroundStyle(.readableSecondary)
        }
      }
    }
  }

  private func panel(_ results: [InspectorSearch.Result]) -> some View {
    @Bindable var state = state
    return ZStack {
      VStack(spacing: 0) {
        // in the pane it filters, as a sidebar's filter field is, not in the
        // window's toolbar. read here, so that a request redraws the field
        SearchField(model: model, text: $state.filter, prompt: "Adjustments and modules",
                    focusRequested: model.findRequested,
                    focused: { model.findRequested = false },
                    move: { state.selection = InspectorSearch.move(state.selection, by: $0, in: results.map(\.id)) },
                    submit: {
                      guard let r = results.first(where: { $0.id == state.selection }) ?? results.first else { return false }
                      open(r)
                      return true
                    })
          .padding(.horizontal)
          .padding(.top, 8)
        ZStack {
          // its room, so that the field is at the top
          Color.clear
          if fill.list {
            ModuleList(model: model, fill: fill, showHidden: showHidden)
              .modifier(ShownWhole(model: model, fill: fill, mode: .modules))
              // kept while searching, only hidden: building its rows again
              // after each search cost the main thread 100 ms. at opacity 0
              // it is out of the accessibility tree, and the results above
              // take the clicks. switching its hit testing or accessibility
              // as well reloaded every row, 40-50 ms a keystroke
              .opacity(searching ? 0 : 1)
          }
          if searching, !model.modules.isEmpty { SearchResults(results: results, selection: $state.selection, open: open) }
        }
        .padding(.top, 8)
      }
      .modifier(UnderPane(model: model))
      // always as when it is shown: only its offset changes with the mode
      AdjustPane(model: model, fill: fill, showHidden: showHidden)
        .padding(.top, HistogramPanel.height(model))
        .modifier(ShownWhole(model: model, fill: fill, mode: .adjust))
        .modifier(OverPane(model: model, mode: .adjust))
      InfoPane(model: model, fill: fill)
        .modifier(ShownWhole(model: model, fill: fill, mode: .info))
        .modifier(OverPane(model: model, mode: .info))
    }
    .modifier(WithHistogram(model: model, fill: fill))
    .modifier(CountsHistogram(model: model))
  }

  private func open(_ r: InspectorSearch.Result) { state.open(r, in: model) }
}

/// the Modules pane: every module's settings, with controls generated from
/// darktable's description of its parameters
struct ModuleList: View {
  let model: EditorModel
  let fill: InspectorFill
  let showHidden: Bool
  @AppStorage(HiddenModules.showKey) private var showHiddenModules = false

  private var state: InspectorState { model.inspector }

  // a List, not a Form: it lays out only the rows on screen, where a Form
  // re-laid out every module on each edit. three groups (ModuleGroups):
  // the favorites, the rest, and the modules that only set up the image,
  // each a group that opens and closes, as a sidebar's section does. a
  // group with no modules has no header either
  var body: some View {
    ScrollViewReader { proxy in
      List {
        let listing = listing
        let listed = listing.listed
        let favorites = listed.favorites.filter { listing.shown.contains($0.id) }
        // the groups' headers stay while an image's rows go in: taking
        // them out and back with the rows cost the open 10 ms more
        if fill.sized, !listed.groups.favorites.isEmpty {
          Section(isExpanded: sectionBinding(.favorites, open: listed.favoritesOpen)) {
            ForEach(favorites, id: \.id) { row($0, listing) }
              // instances move together: Favorites.moving
              .onMove { from, to in
                state.moveFavorites(rows: favorites.map(\.info.op), from: from, to: to)
              }
          } header: {
            // in the readable color: the sidebar's own came out at about 2:1
            Text("Favorites").foregroundStyle(.readableSecondary)
          }
        }
        if fill.sized, !listed.groups.rest.isEmpty {
          Section(isExpanded: sectionBinding(.rest, open: listed.restOpen)) {
            ForEach(listed.rest.filter { listing.shown.contains($0.id) }, id: \.id) { row($0, listing) }
          } header: {
            Text("Modules").foregroundStyle(.readableSecondary)
          }
        }
        if fill.sized, !listed.groups.pipeline.isEmpty {
          Section(isExpanded: Binding(
            get: { listed.pipelineOpen },
            set: { open in withAnimation(.easeInOut(duration: 0.2)) {
              state.setPipelineOpen(open, modified: listed.pipelineModified)
            } })) {
            ForEach(listed.pipeline.filter { listing.shown.contains($0.id) }, id: \.id) {
              row($0, listing, switchless: true)
            }
          } header: {
            Text("Image Pipeline")
              .foregroundStyle(.readableSecondary)
              .help("Modules that are always on and set up the image")
          }
        }
      }
      .listStyle(.sidebar)
      .environment(\.scrollPause, state.scrollPause)
      // scrolled by hand only: the rows that Tab, VoiceOver or a search
      // result scrolls to are there for the next key at once
      .onReceive(NotificationCenter.default.publisher(for: NSScrollView.didLiveScrollNotification)) { [state] in
        if ($0.object as? NSScrollView)?.documentView is NSTableView { state.scrollPause.moved() }
      }
      .onChange(of: state.highlighted) {
        guard let id = state.highlighted, let r = state.revealed, r.id == id else { return }
        guard InspectorMode.holding(module: r.module, setting: r.setting) == .modules else { return }
        let target = r.setting == nil ? r.module : id
        let anchor: UnitPoint = r.setting == nil ? .top : .center
        // the list inserts the opened module's rows after this update, and
        // animates them in: scrolled at once, a row far down was not there
        // yet and nothing moved. again once the rows are in place
        Task {
          for wait in [Duration.milliseconds(50), .milliseconds(300)] {
            try? await Task.sleep(for: wait)
            proxy.scrollTo(target, anchor: anchor)
          }
        }
      }
    }
  }

  /// the Favorites or Modules group's disclosure, which animates as the
  /// Image Pipeline group's does
  private func sectionBinding(_ group: ModuleGroups.Group, open: Bool) -> Binding<Bool> {
    Binding(get: { open }, set: { open in
      withAnimation(.easeInOut(duration: 0.2)) { state.setSectionOpen(group, open) }
    })
  }

  /// a module's rows: its header and, open, its settings. `switchless`:
  /// in the Image Pipeline group, where no module has a switch
  private func row(_ module: ModuleState, _ listing: Listing, switchless: Bool = false) -> some View {
    ModuleSection(model: model, module: module, showHidden: showHidden,
                  hiddenModule: state.hiddenOps.contains(module.info.op), grayed: showHiddenModules,
                  favorite: state.favorites.contains(module.info.op), switchless: switchless,
                  afterOpen: listing.afterOpen.contains(module.id),
                  settingsLimit: module.id == listing.last ? listing.partial : nil,
                  revealed: state.revealed?.module == module.id ? state.revealed?.setting : nil,
                  highlighted: state.highlighted?.hasPrefix(module.id + "/") == true ? state.highlighted : nil,
                  isExpanded: state.expanded.contains(module.id),
                  expand: { open, all in
                    model.disclose(module, open: open, all: all, listed: visible.map(\.id))
                  })
  }

  /// what the list shows while it fills
  private struct Listing {
    let listed: InspectorState.Listed
    /// the modules in the list yet, and how many they are
    let shown: Set<String>
    let count: Int
    /// the last of them, and how many of its settings rows show
    let last: String?
    let partial: Int?
    /// modules after an open one in the same group: their header keeps
    /// a gap from its settings
    let afterOpen: Set<String>
  }

  /// the visible modules in the list yet, and how many of the last
  /// one's settings rows (InspectorFill)
  private var listing: Listing {
    let listed = groups
    let all = listed.modules
    let shown = ListBatches.shown(rows: Self.rows(all, state), allowed: fill.modules)
    let prefix = all.prefix(shown.items)
    let afterOpen = [listed.favorites, listed.rest, listed.pipeline].flatMap { group in
      zip(group, group.dropFirst()).filter { state.expanded.contains($0.0.id) }.map(\.1.id)
    }
    return Listing(listed: listed, shown: Set(prefix.map(\.id)), count: prefix.count, last: prefix.last?.id,
                   partial: shown.partial, afterOpen: Set(afterOpen))
  }

  /// a module's rows: its header and, open, its own controls and about
  /// one per setting
  static func rows(_ modules: [ModuleState], _ state: InspectorState) -> [Int] {
    modules.map {
      1 + (state.expanded.contains($0.id) ? $0.fields.count + (ModuleSection.hasHandMade($0.info.op) ? 1 : 0) : 0)
    }
  }

  private var groups: InspectorState.Listed {
    state.groups(model, showHidden: showHidden, showHiddenModules: showHiddenModules,
                 candidates: model.moduleCandidates.value)
  }

  private var visible: [ModuleState] { groups.modules }
}

/// the search's results, one line each: a module, or a setting under its
/// module's name. a hidden setting is dimmed, with its reason. plain rows
/// in a lazy stack, not a List: a List's table sized its rows on the main
/// thread, 70-100 ms on the first key of a search
struct SearchResults: View {
  let results: [InspectorSearch.Result]
  @Binding var selection: String?
  let open: (InspectorSearch.Result) -> Void

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(results) { r in
            SearchResultRow(result: r, selected: r.id == selection) { open(r) }
          }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
      }
      .onChange(of: selection) { if let selection { proxy.scrollTo(selection) } }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Search results")
    .accessibilityIdentifier("search-results")
  }
}

/// a tapped text, not a Button, and without a tooltip: a screenful of
/// Buttons with tooltips cost the main thread 50 ms on a search's first
/// key. VoiceOver still finds a button that opens it
struct SearchResultRow: View {
  let result: InspectorSearch.Result
  let selected: Bool
  let open: () -> Void

  var body: some View {
    // a hidden setting's name grayed out, as in the list, and why it is
    // hidden readable as text
    VStack(alignment: .leading, spacing: 1) {
      Text(result.title)
        .lineLimit(1)
        .truncationMode(.middle)
        .foregroundStyle(selected ? AnyShapeStyle(.white) : result.reason == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.readableTertiary))
      if let reason = result.reason {
        Text(reason)
          .font(.caption)
          .lineLimit(1)
          .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.readableSecondary))
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(selected ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 5))
    .contentShape(Rectangle())
    .onTapGesture(perform: open)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(result.title)
    .accessibilityValue(result.reason ?? "")
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(.default, open)
  }
}

struct ModuleSection: View {
  let model: EditorModel
  let module: ModuleState
  /// View > Show Hidden Settings is on
  let showHidden: Bool
  /// the user hid the module (HiddenModules): listed only while it is on,
  /// opened from the search, or View > Show Hidden Modules is on
  var hiddenModule = false
  /// a hidden module's name is grayed out: Show Hidden Modules is on
  var grayed = false
  /// the user pinned its op to the top (Favorites)
  var favorite = false
  /// in the Image Pipeline group: always on, shown without a switch
  var switchless = false
  /// the module before is open: the header keeps a gap from its settings
  var afterOpen = false
  /// while the list fills: how many of its rows under the header show
  /// yet (its own controls count as one). nil: all
  var settingsLimit: Int? = nil
  /// a setting opened from the search: shown even while hidden
  let revealed: String?
  /// "module id/param name" of a setting, or "module id/" of the module,
  /// opened from the search a moment ago
  let highlighted: String?
  let isExpanded: Bool
  /// opens (true) or closes the module; with the second true, every
  /// module listed
  let expand: (Bool, Bool) -> Void

  var body: some View {
    // the header is a row, not a section's header: a sidebar list gives a
    // section header its own disclosure chevron, shown on hover, which
    // pushed the header's buttons aside as it came and went, and lays the
    // header out wider than its row, so that its last button ran past the
    // panel's edge. a row keeps the rows' margins. no Section around
    // them either: an empty section header still added 13 pt per module
    Group {
      header
      if isExpanded { SettingsPanel { settings } }
    }
  }

  @ViewBuilder private var settings: some View {
    let ownRows = Self.hasHandMade(module.info.op) ? 1 : 0
    if (settingsLimit ?? 1) > 0 { handMade }
    // settings that do not apply, given the others and the image, are
    // left out, as darktable's own modules hide them
    let layout = module.layout(in: model)
    // the hidden settings say this themselves when shown
    if settingsLimit == nil, !showHidden, let note = layout.note {
      Text(note)
        .font(.caption)
        .foregroundStyle(.readableSecondary)
    }
    let byName = Dictionary(layout.rows.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
    let shown = module.fields.filter { reason(byName[$0.info.name]?.visibility, $0.info) != nil }
    // keyed as the search's results are, "module id/param name": the list
    // scrolls to a row by its ForEach id, not by an .id() on the row
    let rows = ParamRules.ordered(shown, op: module.info.op, name: \.info.name)
      .prefix(settingsLimit.map { max(0, $0 - ownRows) } ?? .max)
      .map { (id: "\(module.id)/\($0.info.name)", field: $0) }
    ForEach(rows, id: \.id) { id, field in
      let row = byName[field.info.name]
      let control = FieldControl(
        field: field,
        choices: (showHidden ? row?.allChoices : row?.choices) ?? [],
        label: row?.label,
        display: row?.display,
        special: ParamRules.control(of: field.info, op: module.info.op),
        range: row?.range
      ) { model.set(module, field, value: $0) }
      Group {
        if let why = reason(row?.visibility, field.info), !why.isEmpty {
          control.disabled(true).hiddenReason(why)
        } else {
          control
        }
      }
      .modifier(SettingHighlight(on: highlighted == id))
      .containerValue(\.settingID, id)
    }
    if settingsLimit == nil, module.withoutControls > 0 {
      Text("\(module.withoutControls) more settings without controls yet")
        .font(.caption)
        .foregroundStyle(.readableSecondary)
    }
  }

  /// the header, the same to the eye either way: while the list scrolls a
  /// row comes in with its switch and name alone, and gets the rest once
  /// the list rests. all of it at once took 9 ms, longer than a display
  /// frame at 120 Hz
  private var header: some View {
    CompletedAtRest(pause: model.inspector.scrollPause) { completeHeader } early: {
      // with the slots' room, for a name long enough to truncate
      switchAndName(help: false) { Color.clear.frame(width: ModuleHeader.slotsWidth - ModuleHeader.trailingOverhang, height: 1) }
        .modifier(HeaderRow(module: module, highlighted: headerHighlighted, afterOpen: afterOpen))
    }
  }

  private var headerHighlighted: Bool { highlighted == "\(module.id)/" }

  /// the switch and the name, then `slots`
  private func switchAndName(help: Bool = true, @ViewBuilder slots: () -> some View) -> some View {
    let name = module.name
    return HStack(spacing: ModuleHeader.nameSpacing) {
      // the label stays, hidden, so VoiceOver says which module it is
      if !switchless {
        Toggle(name, isOn: Binding(
          get: { module.enabled },
          set: { model.switchFromHeader(module, on: $0) }))
        .toggleStyle(.checkbox)
        .labelsHidden()
        .frame(width: ModuleHeader.switchWidth)
        .tint(.neutralControl)
        .disabled(!module.info.canDisable)
        .modifier(HelpTag(text: !help ? nil : module.info.canDisable ? "Turn the module on or off"
                                                                     : "This module is always on"))
      }
      // the name and the room after it open and close the module, as
      // the chevron does (NameToggle)
      HStack(spacing: ModuleHeader.nameSpacing) {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            // the size and weight a sidebar's section header has
            Text(name)
              .font(.subheadline.bold())
              .foregroundStyle(hiddenModule && grayed ? AnyShapeStyle(.readableTertiary)
                               : module.enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.readableSecondary))
              .accessibilityLabel(ModuleHeader.spokenName(name, modified: !atDefaults))
              .modifier(FocusedTrait(module: module))
            // a name given by hand stands for the module's: which one it is
            // follows, quieter
            if module.label.named {
              Text(DisplayText.sentence(module.info.name))
                .font(.subheadline)
                .foregroundStyle(.readableSecondary)
            }
          }
          // set apart from the defaults. outside the names, which truncate
          // before it does
          if !atDefaults { ModifiedDot() }
        }
        // listed while hidden: on in the image, opened from the search, or
        // shown with View > Show Hidden Modules
        if hiddenModule {
          Text("Hidden")
            .font(.caption)
            .foregroundStyle(.readableSecondary)
            .layoutPriority(1)
        }
        Spacer(minLength: 0)
      }
      .modifier(NameToggle(toggle: { disclose(!isExpanded, all: $0) }))
      slots()
    }
    .lineLimit(1)
  }

  /// with reset and the disclosure, each in its own slot
  /// (ModuleHeader.Slot). its commands are the context menu's
  /// (ModuleCommandItems)
  private var completeHeader: some View {
    let name = module.name
    return switchAndName {
      // the two in one color, at 4.5:1 (SlotHighlight). the chevron's ink lies on the rows' trailing margin, its slot past
      // it (ModuleHeader.trailingOverhang). the row takes no pointer
      // there: the outer part of the chevron's hover fill takes no click,
      // its glyph does. negative row insets did no better
      HStack(spacing: ModuleHeader.spacing) {
        ForEach(ModuleHeader.Slot.allCases, id: \.self) { slot in
          trailing(slot, name: name)
            .frame(width: ModuleHeader.slotWidth)
        }
      }
      .padding(.trailing, -ModuleHeader.trailingOverhang)
    }
    // the chevron and reset show while the pointer is anywhere on the row
    .modifier(HeaderHover())
    .modifier(FocusedHeader(model: model, module: module))
    .modifier(HeaderRow(module: module, highlighted: headerHighlighted, afterOpen: afterOpen))
    .contextMenu { ModuleCommandItems(model: model, module: module, menu: .context) }
    // VoiceOver reaches each control in the row; the header's actions
    // are offered on each of them too
    .accessibilityAction(named: isExpanded ? "Collapse" : "Expand") { disclose(!isExpanded, all: false) }
    .accessibilityAction(named: "Reset \(name)") { model.reset(module) }
    .accessibilityAction(named: "New Instance") { model.newInstance(of: module, duplicate: false) }
    .accessibilityAction(named: "Duplicate") { model.newInstance(of: module, duplicate: true) }
    .accessibilityAction(named: "Rename") { model.askForName(of: module) }
    .accessibilityAction(named: "Delete") { model.deleteInstance(module) }
    .accessibilityAction(named: favorite ? "Remove from Favorites" : "Add to Favorites") {
      model.inspector.setFavorite(module.info.op, !favorite)
    }
    .accessibilityAction(named: hiddenModule ? "Show Module" : "Hide Module") {
      model.inspector.setHidden(module.info.op, !hiddenModule)
    }
  }

  @ViewBuilder private func trailing(_ slot: ModuleHeader.Slot, name: String) -> some View {
    switch slot {
    case .reset:
      // left out, not dimmed, with nothing to reset (UI principles); its
      // slot stays
      if atDefaults {
        Color.clear.frame(height: 1)
      } else {
        ResetButton(name: name, modified: true) { model.reset(module) }
          .help(module.info.otherFields > 0
                ? "Reset the settings shown here to their defaults"
                : "Reset the module's settings to their defaults")
      }
    case .disclosure:
      // shown while the row is hovered or the chevron has the keyboard
      // focus, as a Mac sidebar's (ModuleHeader.disclosureShown)
      DisclosureChevron(title: name, isExpanded: isExpanded,
                        help: isExpanded ? "Hide the settings (Option-click: every module)"
                                         : "Show the settings (Option-click: every module)",
                        disclose: disclose)
    }
  }

  private func disclose(_ open: Bool, all: Bool) {
    expand(open, all)
  }

  /// as the header shows it: read from the layout, not from every setting
  /// (SectionLayout)
  private var atDefaults: Bool { module.layout(in: model).atDefaults }

  /// whether handMade has controls for the module
  static func hasHandMade(_ op: String) -> Bool {
    ["colorin", "colorout", "spektrafilm", "temperature", "negadoctor", "flip", CropAspect.op].contains(op)
      || CurveLayout.of(op) != nil
  }

  /// the modules' own controls, in place of darktable's for some settings
  @ViewBuilder private var handMade: some View {
    if module.info.op == "colorin" {
      ProfilePicker(model: model, module: module, slot: .input)
      ProfilePicker(model: model, module: module, slot: .work)
    }
    if module.info.op == "colorout" { ProfilePicker(model: model, module: module, slot: .export) }
    if module.info.op == "spektrafilm" {
      SpektrafilmControls(model: model, module: module, showHidden: showHidden)
    }
    if module.info.op == "temperature" {
      WhiteBalanceControls(model: model, module: module, showHidden: showHidden)
    }
    if module.info.op == "negadoctor" {
      NegadoctorControls(model: model, module: module, showHidden: showHidden)
    }
    if module.info.op == "flip" { OrientationControls(model: model) }
    if module.info.op == CropAspect.op { CropAspectControls(model: model, module: module) }
    if let layout = CurveLayout.of(module.info.op) {
      CurveControls(model: model, module: module, layout: layout)
    }
  }

  /// nil to leave the field out, "" to show it, otherwise why it is
  /// hidden: shown that way with Show Hidden Settings, or opened from the search
  private func reason(_ visibility: ParamRules.Visibility?, _ field: ParamField) -> String? {
    switch visibility ?? .shown {
    case .shown: ""
    case .hidden(let why): showHidden || revealed == field.name ? why : nil
    case .never: nil
    }
  }
}

/// all but `expand`, which is made anew each time the list is evaluated: every
/// row on screen was then evaluated with it. not through .equatable(): in the
/// list that stalled a scroll past open modules, 200 ms
extension ModuleSection: @MainActor Equatable {
  static func == (a: Self, b: Self) -> Bool {
    a.model === b.model && a.module === b.module && a.showHidden == b.showHidden && a.hiddenModule == b.hiddenModule
      && a.grayed == b.grayed && a.favorite == b.favorite && a.switchless == b.switchless && a.afterOpen == b.afterOpen
      && a.settingsLimit == b.settingsLimit && a.revealed == b.revealed && a.highlighted == b.highlighted
      && a.isExpanded == b.isExpanded
  }
}

/// a module header's row in the list: its size and what lies behind it
private struct HeaderRow: ViewModifier {
  let module: ModuleState
  let highlighted: Bool
  let afterOpen: Bool

  func body(content: Content) -> some View {
    content
      // the slots' height, with or without them
      .frame(minHeight: ModuleHeader.slotWidth)
      .modifier(SettingHighlight(on: highlighted, vertical: 0))
      .modifier(FocusedTint(module: module))
      // with the list's own inset of 4 pt each side, a row of 32 pt
      .frame(minHeight: 24)
      // the panel above ends before it
      .padding(.top, afterOpen ? 4 : 0)
  }
}

/// a row's content, which while its list scrolls is `early`'s until the
/// list rests (ScrollPause). a row that has come in complete stays so, and
/// every row does with VoiceOver or Switch Control on: what they are on
/// must not be replaced under them
private struct CompletedAtRest<Complete: View, Early: View>: View {
  let pause: ScrollPause
  @ViewBuilder let complete: Complete
  @ViewBuilder let early: Early
  @State private var isComplete: Bool

  init(pause: ScrollPause, @ViewBuilder complete: () -> Complete, @ViewBuilder early: () -> Early) {
    self.pause = pause
    self.complete = complete()
    self.early = early()
    _isComplete = State(initialValue: !pause.moving || Self.neverEarly)
  }

  private static var neverEarly: Bool {
    let workspace = NSWorkspace.shared
    return workspace.isVoiceOverEnabled || workspace.isSwitchControlEnabled
  }

  var body: some View {
    // in a stack, so that the list has one row all along: without it, it took
    // the change for a row gone and another come, and compared all of them
    ZStack {
      if isComplete {
        complete
      } else {
        early.task { if await pause.rested() { isComplete = true } }
      }
    }
  }
}

/// a disclosure button filling a slot ModuleHeader.slotWidth square, its
/// chevron centered in the slot.
/// with keyboard navigation on, right opens and left closes, as an
/// outline view's arrows do; Option goes to every module
struct DisclosureChevron: View {
  let title: String
  let isExpanded: Bool
  let help: String
  /// open (true) or close; the second is true with Option
  let disclose: (Bool, Bool) -> Void
  @Environment(\.headerHovered) private var rowHovered
  @FocusState private var focused: Bool

  var body: some View {
    Button {
      let option = (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.option)
      disclose(!isExpanded, option)
    } label: {
      Label(isExpanded ? "Collapse \(title)" : "Expand \(title)", systemImage: "chevron.right")
        .labelStyle(.iconOnly)
        .fontWeight(.semibold)
        // a step smaller than the text's; the hit target stays the slot
        .imageScale(.small)
        .rotationEffect(.degrees(isExpanded ? 90 : 0))
    }
    // the glyph hidden, not the button: the slot stays, and VoiceOver
    // still finds the button, which at opacity 0 left the tree
    .buttonStyle(SlotButtonStyle(reveal: rowHovered || focused))
    // named here too: a hidden glyph's label is not read
    .accessibilityLabel(isExpanded ? "Collapse \(title)" : "Expand \(title)")
    .focused($focused)
    .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
      disclose(press.key == .rightArrow, press.modifiers.contains(.option))
      return .handled
    }
    .help(help)
  }
}

extension View {
  /// a setting's row at macOS's small control size, its name and value in
  /// the small controls' 11 pt: the user found the regular size too big
  /// for an inspector of many sliders (F85). notes keep their caption size
  func settingRowSize() -> some View {
    controlSize(.small).font(.subheadline)
  }

  /// why a setting is hidden, under it, while View > Show Hidden Settings
  /// shows it. a control is disabled too, which VoiceOver reads as dimmed
  func hiddenReason(_ reason: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      self
      Text(reason)
        .font(.caption)
        .foregroundStyle(.readableSecondary)
    }
  }
}

/// a header's name, and the room after it up to its slots, opening and
/// closing it as its chevron does (ModuleHeader.nameClick). the switch
/// and the slots keep their own clicks
struct NameToggle: ViewModifier {
  /// with true, every listed module goes the same way (Option)
  let toggle: (Bool) -> Void

  func body(content: Content) -> some View {
    content
      .contentShape(.rect)
      .onTapGesture {
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        var held: ModuleHeader.ClickModifiers = []
        if flags.contains(.option) { held.insert(.option) }
        if flags.contains(.control) { held.insert(.control) }
        if case .toggle(let all)? = ModuleHeader.nameClick(held) { toggle(all) }
      }
  }
}

/// a module header's reset arrow, shown as its chevron is: while the row
/// is hovered or the button has the keyboard focus (ModuleHeader.resetShown)
struct ResetButton: View {
  let name: String
  let modified: Bool
  let reset: () -> Void
  @Environment(\.headerHovered) private var rowHovered
  @FocusState private var focused: Bool

  var body: some View {
    Button("Reset \(name)", systemImage: "arrow.counterclockwise", action: reset)
      .labelStyle(.iconOnly)
      // the glyph hidden, not the button, as the chevron's
      .buttonStyle(SlotButtonStyle(reveal: ModuleHeader.resetShown(modified: modified, rowHovered: rowHovered,
                                                                   focused: focused)))
      .accessibilityLabel("Reset \(name)")
      .focused($focused)
  }
}

/// the mark after a modified module's name: drawn only, VoiceOver hears
/// it in the name (ModuleHeader.spokenName). centered on the lowercase
/// letters, the way a list's unread dot sits on its text
struct ModifiedDot: View {
  static let size = 5.0
  /// half the header font's x-height above the baseline
  static let headerCenter = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .subheadline).pointSize,
                                              weight: .bold).xHeight / 2
  var center = headerCenter

  var body: some View {
    Circle()
      .fill(Color(nsColor: .tertiaryLabelColor))
      .frame(width: Self.size, height: Self.size)
      .alignmentGuide(.firstTextBaseline) { $0.height / 2 + center }
      .accessibilityHidden(true)
  }
}

/// an icon-only button filling its slot, square, with ButtonHighlight's
/// hover and pressed fills inside it
struct SlotButtonStyle: ButtonStyle {
  /// false: the glyph shows only while the button is hovered or pressed
  var reveal = true

  func makeBody(configuration: Configuration) -> some View {
    SlotHighlight(pressed: configuration.isPressed, reveal: reveal) { configuration.label }
  }
}

/// ButtonHighlight's fill behind a control in a slot ModuleHeader.slotWidth
/// square, shown while the pointer is over it. the pointer stays the
/// arrow: the HIG keeps the pointing hand for links
struct SlotHighlight<Content: View>: View {
  var pressed = false
  /// see SlotButtonStyle.reveal
  var reveal = true
  @ViewBuilder let content: Content
  @State private var hovered = false
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    let phase = ButtonHighlight.phase(hovered: hovered, pressed: pressed, enabled: isEnabled)
    content
      .opacity(ModuleHeader.disclosureShown(rowHovered: reveal, focused: false, highlighted: phase != .rest) ? 1 : 0)
      .frame(width: ModuleHeader.slotWidth, height: ModuleHeader.slotWidth)
      .foregroundStyle(ButtonHighlight.iconIsPrimary(phase) ? AnyShapeStyle(.primary)
                                                            : AnyShapeStyle(.readableSecondary))
      .background(HighlightFill(alpha: ButtonHighlight.fillAlpha(phase)))
      .contentShape(.rect)
      .onHover { hovered = $0 }
  }
}

/// the fill behind an icon button or a focused header. not .primary, which is
/// no pure black or white
struct HighlightFill: View {
  let alpha: Double
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    RoundedRectangle(cornerRadius: ButtonHighlight.cornerRadius)
      .fill((colorScheme == .dark ? Color.white : .black).opacity(alpha))
  }
}

/// whether the pointer is over a module header's row, for its chevron
/// and reset. kept here, not in the module's view, so that a change
/// redraws those alone and not the module's settings
///
/// a row that passes under a resting pointer while the list scrolls would
/// show its buttons for a moment and hide them again: it waits until the
/// list rests (ScrollPause)
struct HeaderHover: ViewModifier {
  @State private var hovered = false
  @State private var pointer = Pointer()
  @Environment(\.scrollPause) private var pause
  /// the headers made so far, as the pointer reaches them, for a
  /// measurement that has none (ScrollMeasure). nil: nobody asked
  @MainActor static var made: [(Bool) -> Void]?

  func body(content: Content) -> some View {
    content
      .contentShape(.rect)
      .onHover(perform: hover)
      .environment(\.headerHovered, hovered)
      .onAppear { Self.made?.append(hover) }
  }

  /// the wait of a row the pointer came over during a scroll
  private final class Pointer { var wait: Task<Void, Never>? }

  private func hover(_ over: Bool) {
    pointer.wait?.cancel()
    guard over, let pause, pause.moving else { return hovered = over }
    pointer.wait = Task { if await pause.rested() { hovered = true } }
  }
}

/// a module or setting the search opened, hidden or not, for a moment,
/// behind its row. on the row's content, not the list row's background,
/// so that a setting's stays inside its panel. it reaches 3 pt past the
/// content on every side, as a module header's 22 pt slots stand above and
/// below its 16 pt checkbox and name, so that it touches no text or
/// control and the two highlights look alike
struct SettingHighlight: ViewModifier {
  let on: Bool
  /// how far it reaches above and below the content: a module header's
  /// slots already reach that far
  var vertical = inset
  static let color = Color.accentColor.opacity(0.25)
  static let inset = (ModuleHeader.slotWidth - ModuleHeader.switchWidth) / 2

  func body(content: Content) -> some View {
    content.background {
      if on {
        RoundedRectangle(cornerRadius: 5)
          .fill(Self.color)
          .padding(.vertical, -vertical)
          .padding(.horizontal, -Self.inset)
      }
    }
  }
}

/// the title of a group of settings that opens and closes it, with the
/// module headers' chevron: over a panel of its own (Adjust's sub-groups,
/// TitledPanel), or as a row of a module's panel (SettingsDisclosure)
struct DisclosureTitle<Leading: View>: View {
  let title: String
  var help = ""
  @Binding var isExpanded: Bool
  /// false: without a chevron, as when there is nothing to disclose
  var expandable = true
  /// over a panel of its own, as a title with a reset is
  var titlesPanel = false
  /// a reset for what the group shows, in a module header's reset slot and
  /// shown as that is: on hover, while something is off its default. the
  /// dot after the title marks that, as a modified module's (F51)
  var reset: (() -> Void)? = nil
  var modified = false
  /// opened from the search a moment ago
  var highlighted = false
  /// before the title, as a module header's switch
  @ViewBuilder var leading: Leading
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    if reset != nil {
      // hovering anywhere on the row shows the reset, as on a module's
      // header
      header.modifier(HeaderHover())
    } else {
      header
    }
  }

  private var header: some View {
    HStack(spacing: 6) {
      leading
      // the title and the room after it open and close the group, as a
      // module's name does
      HStack(spacing: 6) {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          // in the setting names' colors (ReadableLabeledContentStyle): left
          // to the list, it faded to 3:1 while the window was inactive.
          // over a panel in a module name's font, in one in a setting's
          Text(title)
            .font(reset != nil || titlesPanel ? .subheadline.bold() : .subheadline)
            .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.readableTertiary))
            .accessibilityLabel(ModuleHeader.spokenName(title, modified: reset != nil && modified))
          if reset != nil, modified { ModifiedDot() }
        }
        Spacer(minLength: 0)
      }
      .modifier(NameToggle { _ in
        guard expandable else { return }
        withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
      })
      if let reset {
        // the module header's slots (ModuleHeader.Slot): reset, then the
        // chevron
        HStack(spacing: ModuleHeader.spacing) {
          ResetButton(name: title, modified: modified, reset: reset)
            .disabled(!modified)
            // hidden, not dimmed, with nothing to reset; its slot stays
            .opacity(modified ? 1 : 0)
            .accessibilityHidden(!modified)
            .help("Reset these settings to their defaults")
            .frame(width: ModuleHeader.slotWidth)
          if expandable {
            chevron
              // shown always, as before the reset came: only the reset
              // waits for the hover
              .environment(\.headerHovered, true)
          } else {
            Color.clear.frame(width: ModuleHeader.slotWidth, height: 1)
          }
        }
        .padding(.trailing, -ModuleHeader.trailingOverhang)
      } else if expandable {
        chevron
          // in the module headers' chevron column, its ink on the margin
          .padding(.trailing, -ModuleHeader.trailingOverhang)
      }
    }
    .help(help)
    .accessibilityAction(named: isExpanded ? "Collapse" : "Expand") { if expandable { isExpanded.toggle() } }
    .modifier(SettingHighlight(on: highlighted, vertical: 0))
  }

  private var chevron: some View {
    DisclosureChevron(title: title, isExpanded: isExpanded, help: help) { open, _ in
      withAnimation(.easeInOut(duration: 0.2)) { isExpanded = open }
    }
    .foregroundStyle(.readableSecondary)
  }
}

/// a group of settings in a module's panel that opens and closes: its title
/// is a row of the panel, and its settings the rows after it. not a
/// DisclosureGroup: one in the list gave the outline room for disclosure
/// triangles, and from then on every row sat 9 pt further right
struct SettingsDisclosure<Content: View>: View {
  let title: String
  var help = ""
  @Binding var isExpanded: Bool
  @ViewBuilder let content: Content

  var body: some View {
    DisclosureTitle(title: title, help: help, isExpanded: $isExpanded) {}
    if isExpanded { content }
  }
}

/// a new name for an instance, typed straight away
struct RenameSheet: View {
  let title: String
  @Binding var name: String
  let rename: () -> Void
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Rename \(title)").font(.headline)
      TextField("Name", text: $name, prompt: Text("Number the instance"))
        .focused($focused)
        .onSubmit { rename(); dismiss() }
      Text("Leave the name empty to number the instance.")
        .font(.caption)
        .foregroundStyle(.readableSecondary)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button("Rename") { rename(); dismiss() }
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 320)
    .onAppear { focused = true }
  }
}

/// one parameter, as the control its kind calls for
struct FieldControl: View {
  let field: FieldState
  /// for a menu: its choices, and whether each is offered
  let choices: [ParamRules.MenuChoice]
  /// a hand-made control's own name for it, instead of darktable's
  var label: String? = nil
  /// a number shown otherwise than its parameter describes it
  var display: FieldDisplay? = nil
  /// a control of its own in place of the kind's
  var special: ParamRules.Control? = nil
  /// what a number's slider spans and what can be typed; nil for the
  /// parameter's limits
  var range: SliderRange? = nil
  /// the stored value the slider is centered on, nil for one that runs
  /// straight (CenteredSlider)
  var center: Double? = nil
  let set: (Double) -> Void

  private var info: ParamField { field.info }
  private var title: String { label ?? DisplayText.sentence(info.label) }
  private var defaultValue: Double { display?.defaultValue ?? info.defaultValue }
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    control
      .contextMenu { ResetToDefault(field: field, defaultValue: defaultValue, isEnabled: isEnabled, set: set) }
      .modifier(HelpTag(text: display?.help))
  }

  @ViewBuilder private var control: some View {
    switch (special, info.kind) {
    case (.hue, _):
      AnchorHueControl(label: title, value: field.value, set: set)
    case (.placement, _):
      PlacementControl(label: title, value: field.value, set: set)
    case (_, .toggle):
      let toggle = Toggle(title, isOn: Binding(
        get: { field.value != 0 }, set: { set($0 ? 1 : 0) }))
        .tint(.neutralControl)
      if isEnabled {
        toggle
      } else {
        // a disabled checkbox's title is the system's disabled text, about
        // 1.9:1 on the panel: too faint to read the setting's name by
        HStack(spacing: 6) {
          toggle.labelsHidden()
          Text(title).foregroundStyle(.readableTertiary)
        }
      }
    case (_, .choice):
      Picker(title, selection: Binding(
        // NaN or an infinity selects no choice, as ParamRules.choices lists none as current
        get: { field.value.integer() ?? .min }, set: { set(Double($0)) })) {
        let hidden = choices.filter { if case .hidden = $0.offer { true } else { false } }
        ForEach(choices.filter { if case .hidden = $0.offer { false } else { true } }, id: \.option.value) {
          menuItem($0)
        }
        // what Show Hidden Settings reveals, apart: another sensor's
        // methods can share a name with this one's
        if !hidden.isEmpty {
          Section("Not for This Image") {
            ForEach(hidden, id: \.option.value) { menuItem($0) }
          }
        }
      }
      .readableLabel()
    case (_, .float), (_, .int):
      if let range = sliderRange {
        let label = title
        VStack(alignment: .leading, spacing: 2) {
          LabeledContent(label) {
            if isEnabled {
              // an exact value is typed here; the slider is for feel. a
              // typed value may go past the slider, which stretches to
              // show it, up to the parameter's limits
              HStack(spacing: 2) {
                FieldValue(field: field, label: label, format: format, display: display) {
                  set(range.typed($0))
                }
                .frame(width: 64)
                unit
              }
            } else {
              disabledValue
            }
          }
          .readableLabel()
          // labeled for VoiceOver; the label shows above
          FieldSlider(field: field, label: label, range: range, display: display, center: center, set: set)
          .labelsHidden()
          // not on the pop-ups: tinted, their text looked disabled
          .tint(.neutralControl)
          // disabled, it loses its fill but keeps a bright knob that reads
          // as live. a control's shape, not text: the name and value above
          // say what it is
          .opacity(isEnabled ? 1 : 0.45)
        }
      } else {
        let label = title
        LabeledContent(label) {
          if isEnabled {
            HStack(spacing: 2) {
              FieldValue(field: field, label: label, format: format, display: display, commit: set)
                .frame(maxWidth: 80)
              unit
            }
          } else {
            disabledValue
          }
        }
        .readableLabel()
      }
    }
  }

  /// grayed out where it can't be chosen now, as the HIG has a menu item,
  /// with the reason as its help tag
  @ViewBuilder private func menuItem(_ choice: ParamRules.MenuChoice) -> some View {
    let item = Text(DisplayText.sentence(choice.option.label)).tag(choice.option.value)
    switch choice.offer {
    case .unavailable(let why), .hidden(let why): item.selectionDisabled().help(why)
    case .offered, .never: item
    }
  }

  private var format: ValueFormat { .of(info, display: display) }

  private func shown(_ value: Double) -> Double { display?.shown(value) ?? value }

  /// "%" after the number, where it is a percentage
  @ViewBuilder private var unit: some View {
    if let unit = display?.unit, !unit.isEmpty {
      Text(unit).foregroundStyle(.readableSecondary).accessibilityHidden(true)
    }
  }

  /// a grayed-out setting's value: a disabled text field kept the value's
  /// full contrast, which read as live, and took no color of ours
  private var disabledValue: some View {
    Text(format.format(shown(field.value)) + (display?.unit ?? ""))
      .monospacedDigit()
      .foregroundStyle(.readableTertiary)
  }

  private var sliderRange: SliderRange? { range ?? SliderRange.of(info, op: "", display: display) }
}

// the parts of a FieldControl that read the value, each a view of its own:
// during a drag only they update, not the row around them

/// the number field, in the units shown; commits the stored value. while
/// the slider is dragged a plain text over it follows the value in its
/// place: a text field's new text cost the main thread half a display
/// frame each tick. the field itself stays, with its focus and its typing
private struct FieldValue: View {
  let field: FieldState
  let label: String
  let format: ValueFormat
  let display: FieldDisplay?
  let commit: (Double) -> Void

  var body: some View {
    let value = field.slidFrom ?? field.value
    ValueField(label: label, value: display?.shown(value) ?? value, format: format) {
      commit(display?.stored($0) ?? $0)
    }
    .opacity(field.slidFrom == nil ? 1 : 0)
    .overlay(alignment: .trailing) {
      if field.slidFrom != nil { SlidingValue(field: field, format: format, display: display) }
    }
  }
}

/// the number while the slider is dragged, in AppKit's own field as the
/// TextField is: a Text came out darker than it while the window was
/// inactive. its size is given, so that new text lays nothing out
private struct SlidingValue: NSViewRepresentable {
  let field: FieldState
  let format: ValueFormat
  let display: FieldDisplay?

  func makeNSView(context: Context) -> NSTextField {
    let view = NSTextField(labelWithString: "")
    let size: NSControl.ControlSize = switch context.environment.controlSize {
    case .mini: .mini
    case .small: .small
    default: .regular
    }
    view.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: size), weight: .regular)
    view.alignment = .right
    view.setAccessibilityElement(false)
    return view
  }

  func updateNSView(_ view: NSTextField, context: Context) {
    view.stringValue = format.format(display?.shown(field.value) ?? field.value)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
    proposal.replacingUnspecifiedDimensions(by: nsView.intrinsicContentSize)
  }
}

/// the slider, over the span the value calls for
private struct FieldSlider: View {
  let field: FieldState
  let label: String
  let range: SliderRange
  let display: FieldDisplay?
  let center: Double?
  let set: (Double) -> Void
  @State private var hold = SliderHold()

  var body: some View {
    let span = hold.span ?? range.span(showing: field.value)
    let binding = Binding(get: { field.value }, set: set)
    let held = { (held: Bool) in field.slidFrom = held ? field.value : nil }
    if let center {
      let slider = CenteredSlider(center: center)
      HeldSlider(label: label, value: Binding(get: { slider.position(of: field.value, in: span) },
                                              set: { set(slider.value(at: $0, in: span)) }),
                 range: -1...1, span: span, hold: hold, held: held)
    } else if field.info.kind == .int, let step = SliderStops.step(for: span) {
      HeldSlider(label: label, value: binding, range: span, step: step, span: span, hold: hold, held: held)
    } else if field.info.kind == .int {
      HeldSlider(label: label, value: Binding(get: { field.value }, set: { set(SliderStops.snap($0, in: span)) }),
                 range: span, span: span, hold: hold, held: held)
    } else if let display, display.scale < 0 {
      // shown the other way around: the slider moves with the
      // number, as darktable reverses it (bauhaus.c:3868)
      let lo = display.shown(span.upperBound), hi = display.shown(span.lowerBound)
      HeldSlider(label: label, value: Binding(get: { display.shown(field.value) }, set: { set(display.stored($0)) }),
                 range: lo...hi, span: span, hold: hold, held: held)
    } else {
      HeldSlider(label: label, value: binding, range: span, span: span, hold: hold, held: held)
    }
  }
}

/// a number of a hand-made control: its name, the number to type, and its
/// slider below. FieldControl is the one for a parameter as it is stored
struct NumberSliderRow<Accessory: View>: View {
  let label: String
  let value: Double
  let format: ValueFormat
  var unit = ""
  /// VoiceOver reads the unit on its own too, after the field's value
  var readsUnit = false
  let range: ClosedRange<Double>
  var step: Double? = nil
  let slider: Binding<Double>
  let hold: SliderHold
  var held: (Bool) -> Void = { _ in }
  /// false for a number it refuses, with a beep
  let commit: (Double) -> Bool
  /// before the number
  @ViewBuilder let accessory: Accessory

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      LabeledContent(label) {
        HStack(spacing: 6) {
          accessory
          HStack(spacing: 2) {
            ValueField(label: label, value: value, format: format, accept: commit)
              .frame(width: 64)
            if !unit.isEmpty { Text(unit).foregroundStyle(.readableSecondary).accessibilityHidden(!readsUnit) }
          }
        }
      }
      .readableLabel()
      HeldSlider(label: label, value: slider, range: range, step: step, span: range, hold: hold, held: held)
        .labelsHidden()
        .tint(.neutralControl)
    }
  }
}

/// a slider of an edit: from the press to the release it is one step of
/// undo, of the photo it was pressed on (HeldControls)
struct HeldSlider: View {
  let label: String
  let value: Binding<Double>
  let range: ClosedRange<Double>
  var step: Double? = nil
  /// what `hold` keeps while it is held
  let span: ClosedRange<Double>
  let hold: SliderHold
  /// pressed (true), before its first change, and let go, before its step
  /// closes
  var held: (Bool) -> Void = { _ in }
  @Environment(\.heldControls) private var controls

  var body: some View {
    let value = Binding(get: { value.wrappedValue }, set: { if hold.takes { value.wrappedValue = $0 } })
    Group {
      if let step {
        Slider(value: value, in: range, step: step) { Text(label) } onEditingChanged: { press($0) }
      } else {
        Slider(value: value, in: range) { Text(label) } onEditingChanged: { press($0) }
      }
    }
    // gone while it is held, it never hears the release
    .onDisappear { release() }
  }

  private func press(_ pressed: Bool) {
    guard pressed else { return release() }
    hold.pressed(in: controls, span: span)
    held(true)
  }

  private func release() {
    guard hold.isHeld else { return }
    held(false)
    hold.released()
  }
}

/// the context menu's reset, hidden, not dimmed, when there is nothing to
/// reset
private struct ResetToDefault: View {
  let field: FieldState
  let defaultValue: Double
  let isEnabled: Bool
  let set: (Double) -> Void

  var body: some View {
    if isEnabled, field.value != defaultValue {
      Button("Reset to Default") { set(defaultValue) }
    }
  }
}

/// a help tag where there is something to say: an empty one on every
/// control is still a modifier for each to update
private struct HelpTag: ViewModifier {
  let text: String?
  func body(content: Content) -> some View {
    if let text { content.help(text) } else { content }
  }
}

/// a number to type. it commits only text that was edited: it shows the
/// value rounded, and a TextField bound to the value wrote that rounding
/// back when it merely lost focus
struct ValueField: View {
  let label: String
  let value: Double
  let format: ValueFormat
  /// false: the value was refused, and the field shows the old one
  let commit: (Double) -> Bool
  /// the text typed; without any, the field shows the value. formatted in
  /// the body, not copied into state on each change: during a drag that was
  /// a second update a tick
  @State private var typed = TypedNumber()
  @Environment(\.heldControls) private var controls
  @FocusState private var focused: Bool
  /// the value is changing because this field committed it
  @State private var committing = false
  /// Return was pressed: the focus the list takes next goes back
  @State private var returned = false

  init(label: String, value: Double, format: ValueFormat, commit: @escaping (Double) -> Void) {
    self.init(label: label, value: value, format: format, accept: { commit($0); return true })
  }

  /// `accept` answers false for a value it refuses
  init(label: String, value: Double, format: ValueFormat, accept: @escaping (Double) -> Bool) {
    (self.label, self.value, self.format, self.commit) = (label, value, format, accept)
  }

  var body: some View {
    TextField(label, text: Binding(get: { typed.shown(over: value, format: format, commit: commit) },
                                   set: { typed.type($0, in: controls) }))
      .labelsHidden()
      .accessibilityLabel(label)
      .monospacedDigit()
      .multilineTextAlignment(.trailing)
      .focused($focused)
      .onSubmit {
        apply()
        returned = true
        // only the focus taken right after Return; a later click on the
        // canvas still takes it
        Task {
          try? await Task.sleep(for: .milliseconds(300))
          returned = false
          committing = false
        }
      }
      // Esc puts back the value an edit replaced, as Esc does in the
      // search field; in an unedited field it leaves it, so that keys
      // reach the canvas's shortcuts (J) again
      .onExitCommand {
        if let text = typed.text, text != format.format(value) { typed.drop() } else { focused = false }
      }
      // a commit that left the value as it was changes nothing to clear
      // the flag
      .onChange(of: focused) {
        if focused {
          committing = false
        } else if returned {
          // the list ends a row's edit by taking the focus itself, as
          // NSTableView does; Return keeps it in the field, text
          // selected, as NSTextField's Return does everywhere else
          returned = false
          focused = true
        } else {
          apply()
        }
      }
      // the slider, resets, undo, and clamping change the value under the
      // field
      .onChange(of: value) {
        // writes only what changed: a write is another update
        typed.drop()
        // changed from elsewhere while being typed in: the edit ends. the
        // field editor took the new text for typing, which a second ⌘Z
        // put back and leaving the field then committed as a new value;
        // ending the edit drops its undo
        if focused && !committing { focused = false }
        if committing { committing = false }
      }
  }

  private func apply() {
    guard typed.text != nil else { return }
    committing = true
    if !typed.commit() {
      // not a number, or one the setting cannot take: refused whole, as
      // AppKit's formatters refuse one, with the beep and the value shown
      // again
      NSSound.beep()
      committing = false
    }
  }
}

/// a profile a module's params name: a type and, for an ICC file, its
/// name, chosen together from one of darktable's lists. darktable's own
/// controls are the same menus (colorin.c and colorout.c, gui_init)
struct ProfilePicker: View {
  let model: EditorModel
  let module: ModuleState
  let slot: ProfileSlot

  var body: some View {
    let profiles = model.profiles(for: slot)
    let type = module.field(named: slot.typeField)?.value.integer()
    let file = module.texts[slot.fileField] ?? ""
    let selected = type.flatMap { ColorProfile.selected(in: profiles, type: $0, filename: file) }
    Picker(slot.label, selection: Binding(
      get: { selected },
      set: { if let profile = $0 { model.setProfile(module, slot, profile) } })) {
      ForEach(ColorProfile.offered(profiles, selected: selected)) {
        Text(DisplayText.sentence($0.name)).tag(Optional($0))
      }
      // an ICC file that is no longer installed, or a list still loading
      if selected == nil {
        Text(file.isEmpty ? "Unknown profile" : file).tag(ColorProfile?.none)
      }
    }
    .help(slot.help)
    .readableLabel()
  }
}

extension ProfileSlot {
  /// as the menu, and the undo step, name it
  var label: String {
    switch self {
    case .input: "Input profile"
    case .work: "Working profile"
    case .export: "Export profile"
    }
  }

  var help: String {
    switch self {
    case .input: "How the image's colors are read: the camera's or the file's own profile, or one of these."
    case .work: "The color space the modules after this one edit in."
    // it does not change the view: darktable shows the image in the
    // display's profile and uses this one for export (colorout.c,
    // _request_output)
    case .export: "The profile exported images are converted to. The image here is shown in the display's profile."
    }
  }
}

/// View > Show Hidden Settings: the settings the rules hide, shown grayed
/// out with the reason. a preference, kept across launches
enum HiddenSettings {
  static let key = "showHiddenSettings"
}

/// the orientation module's buttons, in place of its menu of the eight
/// orientations: each turns the image as shown, as Image > Rotate Left
/// and the rest do, with Preview's symbols
struct OrientationControls: View {
  let model: EditorModel

  var body: some View {
    HStack {
      ControlGroup {
        button(.rotateLeft)
        button(.rotateRight)
      }
      ControlGroup {
        button(.flipHorizontal)
        button(.flipVertical)
      }
    }
    .fixedSize()
  }

  private func button(_ turn: Orientation.Turn) -> some View {
    Button(turn.title, systemImage: turn.symbol) {
      if let flip = model.orientationModule { model.focusEdited(flip) }
      model.turn(turn)
    }
      .labelStyle(.iconOnly)
      .help(turn.title, turn.shortcut)
  }
}

extension Orientation.Turn {
  /// Preview's symbols for its Tools menu's items
  var symbol: String {
    switch self {
    case .rotateLeft: "rotate.left"
    case .rotateRight: "rotate.right"
    case .flipHorizontal: "arrow.trianglehead.left.and.right.righttriangle.left.righttriangle.right"
    case .flipVertical: "arrow.trianglehead.up.and.down.righttriangle.up.righttriangle.down"
    }
  }
}

/// the Image menu: turning the image, with Preview's names and shortcuts
/// (⌘L, ⌘R; none for the flips). Preview keeps these in Tools and Photos
/// in an Image menu; this app has no Tools menu, and the HIG places
/// app-specific menus between View and Window
struct ImageCommands: Commands {
  let model: EditorModel

  var body: some Commands {
    CommandMenu("Image") {
      item(.rotateLeft)
      item(.rotateRight)
      item(.flipHorizontal)
      item(.flipVertical)
      Divider()
      // Lightroom's key for its crop tool, with a checkmark while the mode
      // is on. a plain key, so it does not reach the menu while a text
      // field is being typed in. ⌘R turns the image, which the crop
      // pane does too: the two are related
      Toggle("Crop", isOn: Binding(get: { model.cropping }, set: { _ in model.press(.crop) }))
        .keyboardShortcut(InspectorMode.crop.shortcut)
        .disabled(!model.canCrop)
      // Lightroom's crop keys, O and X, plain as R is. the choice of
      // overlay is a preference, open outside crop mode; stepping through
      // it and turning the box are for crop mode only
      Menu("Crop Overlay") {
        Picker("Crop Overlay", selection: Binding(get: { model.cropGuide }, set: { model.cropGuide = $0 })) {
          ForEach(CropGuide.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        Divider()
        Button("Next Overlay") { model.cycleCropGuide() }
          .keyboardShortcut(.nextCropOverlay)
          .disabled(!model.cropping)
      }
      Button("Swap Crop Orientation") { model.swapCropOrientation() }
        .keyboardShortcut(model.swapCropShortcut)
        .disabled(!model.canSwapCropOrientation)
      Divider()
      MarkCommandItems(model: model)
      Divider()
      AlbumCommandItems(model: model)
      RemoveCommandItems(model: model)
      Divider()
      // Lightroom Classic's name and key; ⌘R alone turns the image. grayed
      // while cropping: crop mode's Cancel takes back its own changes
      Button("Reset All Settings") { model.resetAll() }
        .keyboardShortcut(.resetAll)
        .disabled(!model.canResetAll)
    }
  }

  private func item(_ turn: Orientation.Turn) -> some View {
    Button(turn.title) { model.turn(turn) }
      .keyboardShortcut(turn.shortcut)
      .disabled(!model.canTurn)
  }
}

struct HiddenSettingsCommands: Commands {
  @AppStorage(HiddenSettings.key) private var showHidden = false
  @AppStorage(HiddenModules.showKey) private var showHiddenModules = false

  var body: some Commands {
    CommandGroup(after: .sidebar) {
      // a checkmark shows it is on: "Hide Hidden Settings" read badly.
      // Finder's shortcut for its hidden files
      Toggle("Show Hidden Settings", isOn: $showHidden)
        .keyboardShortcut(.hiddenSettings)
      // the modules hidden from their context menus, grayed out. ⇧⌘, sits next
      // to Hidden Settings' ⇧⌘. and clashes with nothing (⌘, is Settings)
      Toggle("Show Hidden Modules", isOn: $showHiddenModules)
        .keyboardShortcut(.hiddenModules)
    }
  }
}

extension EnvironmentValues {
  /// the scrolling of the list a row is in
  @Entry var scrollPause: ScrollPause? = nil
  /// the open photo's, for a control that is held or typed in
  @Entry var heldControls: HeldControls? = nil
  /// the pointer is over the module header's row that a view is in; true
  /// elsewhere, where a disclosure always shows
  @Entry var headerHovered = true
}

/// AppKit's search field: SwiftUI's own goes only in a toolbar or a
/// navigation bar. Esc clears it, as in every search field, and in an
/// empty one gives up the focus; the up and down arrows and Return work
/// the list of results below it
struct SearchField: NSViewRepresentable {
  let model: EditorModel
  @Binding var text: String
  let prompt: String
  /// Edit > Find asked for the keyboard focus
  let focusRequested: Bool
  /// the focus asked for is taken
  let focused: () -> Void
  /// an arrow key: -1 up, 1 down
  let move: (Int) -> Void
  /// Return: false when there was nothing to open
  let submit: () -> Bool

  func makeNSView(context: Context) -> NSSearchField {
    let field = PanelSearchField()
    field.placeholderString = prompt
    // each keystroke filters, and so does the clear button
    field.sendsSearchStringImmediately = true
    field.target = context.coordinator
    field.action = #selector(Coordinator.changed(_:))
    field.delegate = context.coordinator
    model.searchField = field
    return field
  }

  func updateNSView(_ field: NSSearchField, context: Context) {
    context.coordinator.parent = self
    if field.stringValue != text { field.stringValue = text }
    // once a request: the change of focus itself updates this view, in the
    // same layout. taking the focus again there changed it again, without
    // end, and `focused`, which ends the request, waits for the layout
    let taken = context.coordinator.requestTaken
    context.coordinator.requestTaken = focusRequested
    guard focusRequested, !taken, let field = field as? PanelSearchField else { return }
    // at once when it can: keys typed straight after ⌘F otherwise reached
    // the canvas, where J shows clipping. one shown by the same request
    // has no window yet, and takes the focus when it gets one
    field.takeFocus()
    let focused = focused
    DispatchQueue.main.async { focused() }
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
    var parent: SearchField
    /// the focus was taken for the request now standing
    var requestTaken = false
    init(_ parent: SearchField) { self.parent = parent }
    @objc func changed(_ sender: NSSearchField) { parent.text = sender.stringValue }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      switch selector {
      case #selector(NSResponder.moveUp(_:)): parent.move(-1)
      case #selector(NSResponder.moveDown(_:)): parent.move(1)
      case #selector(NSResponder.insertNewline(_:)):
        guard parent.submit() else { return false }
      // Esc clears the field, as every search field does; in an empty one
      // it leaves the field, so that a second Esc gives the keys back to
      // the canvas (the HIG says nothing on it; Safari's and Xcode's find
      // fields close on Esc)
      case #selector(NSResponder.cancelOperation(_:)):
        guard control.stringValue.isEmpty else { return false }
        control.window?.makeFirstResponder(nil)
      default: return false
      }
      return true
    }
  }
}

/// a search field that takes the keyboard focus only when clicked or asked
/// for with Edit > Find. as the window's first key view it took it when
/// the window opened, and J then typed into it instead of showing clipping
final class PanelSearchField: NSSearchField {
  override init(frame: NSRect) {
    super.init(frame: frame)
    refusesFirstResponder = true
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override func mouseDown(with event: NSEvent) {
    refusesFirstResponder = false
    super.mouseDown(with: event)
  }

  /// a focus asked for before the field had a window
  private var wantsFocus = false

  func takeFocus() {
    // it has it: taking it again ended its editing, which gave it up
    if let editor = currentEditor() { return editor.selectAll(nil) }
    refusesFirstResponder = false
    wantsFocus = window?.makeFirstResponder(self) != true
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if wantsFocus, window != nil { takeFocus() }
  }

  override func textDidEndEditing(_ notification: Notification) {
    super.textDidEndEditing(notification)
    refusesFirstResponder = true
  }
}

