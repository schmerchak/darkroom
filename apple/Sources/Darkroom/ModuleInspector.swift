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
  let info: ParamField
  var value: Double
  nonisolated var id: String { info.name }

  init(_ info: ParamField) {
    self.info = info
    value = info.value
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
    let info = module.info, op = info.op
    let values = module.values
    let others = others(consultedBy: op)
    let rows = ParamRules.fieldVisibility(
      of: info, values: values, image: image, pipe: pipe, others: others,
      film: op == "spektrafilm" ? film : nil
    ).map { field, visibility in
      let choices = { (hidden: Bool) in
        ParamRules.choices(of: field, in: info, values: values, image: self.image, pipe: self.pipe,
                           others: others, showHidden: hidden)
      }
      return SectionLayout.Row(
        name: field.name, visibility: visibility, choices: choices(false), allChoices: choices(true),
        label: ParamRules.label(of: field, op: op, values: values),
        display: ParamRules.display(of: field, op: op, values: values),
        range: ParamRules.sliderRange(of: field, op: op, values: values))
    }
    return SectionLayout(rows: rows, note: ParamRules.note(of: info, image: image, others: others),
                         atDefaults: module.atDefaults)
  }
}

/// what the inspector shows: its search and which modules are open. the
/// model's, not the view's, so that the automation channel works the
/// search the way typing in it and picking a result do
@MainActor @Observable
final class InspectorState {
  /// the search field's text
  var filter = "" {
    didSet { if filter != oldValue { selection = nil } }
  }
  var showAll = false {
    didSet {
      guard showAll != oldValue else { return }
      pinned = []
      lingering.reset()
    }
  }
  var expanded: Set<String> = ["exposure#0"]
  /// the search result picked with the arrow keys
  var selection: String?
  /// modules opened from the search while off: listed under Active too,
  /// until the list is switched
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
  /// modules switched off in the Active view, still listed in place
  private(set) var lingering = ModuleGroups.Lingering()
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
  /// the Adjust panel's and its sub-groups' open state, as the user left
  /// them (AdjustSection); nil keys the panel
  private(set) var adjustStored: [Adjust.Group?: Bool] = Dictionary(
    uniqueKeysWithValues: ([nil] + Adjust.Group.allCases.map { $0 }).map { ($0, AdjustSection.load($0)) })
  /// those a search result opened for this image, as the module groups'
  /// (sectionOverride)
  private(set) var adjustOverride: [Adjust.Group?: Bool] = [:]

  /// whether the Adjust panel (nil) or one of its sub-groups is open
  func adjustOpen(_ group: Adjust.Group?) -> Bool { adjustOverride[group] ?? adjustStored[group] ?? true }

  /// the user opens or closes the Adjust panel (nil) or a sub-group
  func setAdjustOpen(_ group: Adjust.Group?, _ open: Bool) {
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

  /// a module's switch flipped: switched off in the Active view, it stays
  /// listed until the view is switched or another image opens
  func switched(_ module: ModuleState, on: Bool) {
    lingering.switched(module.id, on: on, showAll: showAll)
  }

  /// another image opened: what lingered goes, and the Image Pipeline group
  /// follows its own rule again
  func imageOpened() {
    lingering.reset()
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

  /// leaves the search for a result: its module opens, scrolled to it,
  /// and the setting is highlighted for a moment
  func open(_ r: InspectorSearch.Result, in model: EditorModel) {
    filter = ""
    selection = nil
    // the search is done, by click or Return: keys go back to the
    // canvas's shortcuts
    model.window?.makeFirstResponder(nil)
    if let target = Adjust.target(module: r.module, setting: r.setting) {
      // the panel and the sub-group open, for this image
      for group in [nil, target.group] where !adjustOpen(group) { adjustOverride[group] = true }
    } else if let m = model.modules.first(where: { $0.id == r.module }) {
      if !m.enabled { pinned.insert(r.module) }
      // a module in a closed group: the group opens
      switch ModuleGroups.group(op: m.info.op, enabled: m.enabled, canDisable: m.info.canDisable,
                                favorites: favorites) {
      case .pipeline: pipelineOverride = true
      case let group: if !sectionOpen(group) { sectionOverride[group] = true }
      }
    }
    if !r.module.hasPrefix("adjust.") { expanded.insert(r.module) }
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
  func groups(_ model: EditorModel, showHidden: Bool, showHiddenModules: Bool) -> Listed {
    let candidates = model.modules.reversed().filter { s in
      !s.info.hidden && !s.info.deprecated && Self.hasSettings(s.info, model, showHidden: showHidden)
    }
    let items = candidates.map { s in
      // read for the switchless modules only: reading every module's
      // values here would redraw the whole list on each edit
      ModuleGroups.Item(id: s.id, op: s.info.op, enabled: s.enabled, canDisable: s.info.canDisable,
                        modified: !s.info.canDisable && !s.atDefaults, hidden: hiddenOps.contains(s.info.op),
                        pinned: pinned.contains(s.id), lingering: lingering.ids.contains(s.id))
    }
    let groups = ModuleGroups.partition(items, favorites: favorites, showAll: showAll,
                                        showHiddenModules: showHiddenModules)
    let modified = ModuleGroups.pipelineModified(items, favorites: favorites)
    return Listed(groups: groups, byID: Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) }),
                  favoritesOpen: sectionOpen(.favorites), restOpen: sectionOpen(.rest),
                  pipelineModified: modified, pipelineOpen: pipelineOpen(modified: modified))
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
      guard !m.hidden, !m.deprecated else { return nil }
      // the live values: a hidden setting's reason follows the edits
      let values = Dictionary(uniqueKeysWithValues: s.fields.map { ($0.info.name, $0.value) })
      let settings = Self.controlled(m, model, values: values).map { field, visibility in
        var why: String?
        if case .hidden(let reason) = visibility { why = reason }
        return InspectorSearch.Setting(name: field.name, label: ParamRules.label(of: field, op: m.op, values: values),
                                       hidden: why)
      }
      return InspectorSearch.Entry(id: s.id, name: s.name, searchable: s.label.searchable(m.name),
                                   settings: settings, nameCounts: Self.hasSettings(m, model, showHidden: showHidden),
                                   hidden: hiddenOps.contains(m.op) ? HiddenModules.reason : nil)
    }
  }

  /// spektrafilm's film menus and data status, white balance's menu and
  /// sliders, and orientation's buttons are controls of their own
  private static func hasSettings(_ m: ModuleInfo, _ model: EditorModel, showHidden: Bool) -> Bool {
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
    let values = values ?? Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    return ParamRules.fieldVisibility(of: m, values: values, image: model.image, pipe: model.pipe,
                                      film: model.film)
      .filter { $0.visibility != .never }
  }
}

/// every module's settings, with controls generated from darktable's
/// description of its parameters
struct ModuleInspector: View {
  @Bindable var model: EditorModel
  /// the inspector is showing
  @Binding var isPresented: Bool
  @AppStorage(HiddenSettings.key) private var showHidden = false
  @AppStorage(HiddenModules.showKey) private var showHiddenModules = false
  /// the instance being renamed, and the name typed so far
  @State private var renaming: ModuleState?
  @State private var newName = ""
  /// the rows let into the list so far, for the image opened
  /// `listedFor`: an opened image's go in a few rows a frame
  @State private var allowed = 0
  @State private var listedFor = 0
  /// the list has been shown: until then it lists nothing, not even the
  /// groups' headers. a first show (after a launch with the inspector
  /// hidden) slides the inspector in, and its rows are sized cold, about
  /// twice as slow as later: they go in one a frame
  @State private var sized = false
  /// Adjust's rows are all in the list: they stay through the next open
  /// (listing)
  @State private var adjustIn = false

  private var state: InspectorState { model.inspector }
  private var searching: Bool { state.searching }

  var body: some View {
    @Bindable var state = state
    let results = state.results(in: model, showHidden: showHidden)
    VStack(spacing: 0) {
      // in the panel it filters, as a sidebar's filter field is, not in the
      // window's toolbar. read here, so that a request redraws the field
      SearchField(model: model, text: $state.filter, prompt: "Modules and settings", focusRequested: model.findRequested,
                  focused: { model.findRequested = false },
                  move: { state.selection = InspectorSearch.move(state.selection, by: $0, in: results.map(\.id)) },
                  submit: {
                    guard let r = results.first(where: { $0.id == state.selection }) ?? results.first else { return false }
                    open(r)
                    return true
                  })
        .padding(.horizontal)
        .padding(.top, 8)
      // it filters the modules, not the search's results: hidden while
      // they show. a first show adds it with the list's headers, a frame
      // after the inspector starts sliding in
      if sized, !searching {
        Picker("Show", selection: $state.showAll) {
          Text("Active").tag(false)
          Text("All").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .tint(.neutralSelection)
        .modifier(OutOfKeyLoopWhileCropping(model: model))
        .padding(.horizontal)
        .padding(.top, 8)
      }
      ZStack {
        modules
          // kept while searching, only hidden: building its rows again
          // after each search cost the main thread 100 ms. at opacity 0 it
          // is out of the accessibility tree, and the results above take
          // the clicks. switching its hit testing or accessibility as well
          // reloaded every row, 40-50 ms a keystroke
          .opacity(searching ? 0 : 1)
        if searching {
          SearchResults(results: results, selection: $state.selection, open: open)
        }
      }
      .padding(.top, 8)
    }
    // hidden, the list does not fill: the crop pane's rows need not wait
    .modifier(CropPaneSwap(model: model, listed: !isPresented || listedFor == model.opened && allowed == .max))
    .task(id: [model.opened, isPresented ? 1 : 0]) { await fill() }
    // negadoctor's picked areas show on the canvas while it is open
    .onChange(of: negadoctorOpen, initial: true) { model.showsPickedAreas = negadoctorOpen }
    // a new instance opens, to be set up
    .onChange(of: model.openedInstance) {
      guard let id = model.openedInstance else { return }
      state.expanded.insert(id)
      model.openedInstance = nil
    }
    // a sheet, not an alert: an alert's text field did not take the focus
    .sheet(item: $renaming) { module in
      RenameSheet(title: module.title, name: $newName) { model.renameInstance(module, to: newName) }
    }
    .overlay {
      // in the readable colors: the system's own left the title at 3:1
      // and the search's description below 4.5:1
      if model.modules.isEmpty {
        ContentUnavailableView {
          Label { Text("No Image").foregroundStyle(.readableSecondary) } icon: {
            Image(systemName: "camera.aperture").foregroundStyle(.readableTertiary)
          }
        }
      } else if searching && results.isEmpty && !model.cropping {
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

  // a List, not a Form: it lays out only the rows on screen, where a Form
  // re-laid out every module on each edit. three groups (ModuleGroups):
  // the favorites, the rest, and the modules that only set up the image,
  // each a group that opens and closes, as a sidebar's section does. a
  // group with no modules has no header either
  private var modules: some View {
    ScrollViewReader { proxy in
      List {
        let listing = listing
        let listed = listing.listed
        let favorites = listed.favorites.filter { listing.shown.contains($0.id) }
        // the everyday edits first, above the module groups, open or
        // closed as they are (design-adjust.md 1)
        if sized, !listing.adjust.isEmpty {
          Section(isExpanded: Binding(get: { state.adjustOpen(nil) }, set: { open in
            withAnimation(.easeInOut(duration: 0.2)) { state.setAdjustOpen(nil, open) }
          })) {
            AdjustRows(model: model, showHidden: showHidden,
                       limit: listing.adjustShown < listing.adjust.count ? listing.adjustShown : nil,
                       partial: listing.adjustPartial)
          } header: {
            Text("Adjust").foregroundStyle(.readableSecondary)
          }
        }
        // the groups' headers stay while an image's rows go in: taking
        // them out and back with the rows cost the open 10 ms more
        if sized, !listed.groups.favorites.isEmpty {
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
        if sized, !listed.groups.rest.isEmpty {
          Section(isExpanded: sectionBinding(.rest, open: listed.restOpen)) {
            ForEach(listed.rest.filter { listing.shown.contains($0.id) }, id: \.id) { row($0, listing) }
          } header: {
            Text("Modules").foregroundStyle(.readableSecondary)
          }
        }
        if sized, !listed.groups.pipeline.isEmpty {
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
      .environment(\.sliderEditing) { [model] in model.dragging($0) }
      .onChange(of: state.highlighted) {
        guard let id = state.highlighted, let r = state.revealed, r.id == id else { return }
        // Adjust's white balance and film menus are drawn by controls of
        // their own, with no row id: their sub-group's header, a few rows up
        let own = Adjust.target(module: r.module, setting: r.setting)?.control.map {
          $0.group == .whiteBalance || $0.ownControl
        } ?? false
        let target = r.setting == nil || own ? r.module : id
        let anchor: UnitPoint = r.setting == nil || own ? .top : .center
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
                    state.expanded = ModuleHeader.expanded(state.expanded, setting: module.id, open: open,
                                                           listed: visible.map(\.id), all: all)
                  }) { renaming in
      newName = renaming.label.named ? renaming.label.suffix ?? "" : ""
      self.renaming = renaming
    }
  }

  /// what the list shows while it fills
  private struct Listing {
    let listed: InspectorState.Listed
    /// the Adjust panel's sub-groups, and how many of them are in the
    /// list yet
    let adjust: [Adjust.Listed]
    let adjustShown: Int
    /// how many controls of the last of them show; nil when all do
    let adjustPartial: Int?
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
  /// one's settings rows. the frame an image arrives in lists none: it
  /// already updates the whole window, and rows in it too stalled the
  /// main thread 46-52 ms instead of 33-42. fill() adds them. Adjust's
  /// rows, the same for every image, stay once they are all in: taken out
  /// and let back in, they cost each open about 8 ms more
  private var listing: Listing {
    let listed = groups
    let all = listed.modules
    let adjust = self.adjust
    let adjustRows = adjustIn ? [] : self.adjustRows(adjust)
    let shown = ListBatches.shown(rows: adjustRows + rows(all), allowed: listedFor == model.opened ? allowed : 0)
    // the panel's sub-groups go in first, header first, as a module's
    // rows do: Light's seven rows in one frame stalled an open 50-75 ms
    let adjustShown = min(shown.items, adjustRows.count)
    let prefix = all.prefix(shown.items - adjustShown)
    let afterOpen = [listed.favorites, listed.rest, listed.pipeline].flatMap { group in
      zip(group, group.dropFirst()).filter { state.expanded.contains($0.0.id) }.map(\.1.id)
    }
    return Listing(listed: listed, adjust: adjust, adjustShown: adjustIn ? adjust.count : adjustShown,
                   adjustPartial: shown.items <= adjustRows.count ? shown.partial : nil, shown: Set(prefix.map(\.id)),
                   count: prefix.count, last: prefix.last?.id,
                   partial: shown.items > adjustRows.count ? shown.partial : nil, afterOpen: Set(afterOpen))
  }

  /// rows the list sizes in one frame, about 7 ms each
  private static let rowsPerFrame = 2

  /// a module's rows: its header and, open, its own controls and about
  /// one per setting
  private func rows(_ modules: [ModuleState]) -> [Int] {
    modules.map {
      1 + (state.expanded.contains($0.id) ? $0.fields.count + (ModuleSection.hasHandMade($0.info.op) ? 1 : 0) : 0)
    }
  }

  /// the Adjust panel's rows, per sub-group: none while it is closed
  private func adjustRows(_ adjust: [Adjust.Listed]) -> [Int] {
    state.adjustOpen(nil) ? adjust.map(\.rows) : []
  }

  /// the Adjust panel's sub-groups, from the values the image opened with
  private var adjust: [Adjust.Listed] { state.adjust(model, showHidden: showHidden, live: false) }

  /// lets the opened image's modules into the list a few rows a frame: an
  /// open module's header first, then its settings. only while the
  /// inspector shows: SwiftUI builds a hidden inspector's list too, and the
  /// rows let in then were all sized in the frame it was first shown, a
  /// 115-125 ms stall after a launch with it hidden
  private func fill() async {
    let image = model.opened
    allowed = ListBatches.start(allowed: allowed, listedFor: listedFor, image: image)
    listedFor = image
    guard isPresented else { return }
    let first = !sized
    if first {
      try? await Task.sleep(for: .milliseconds(16))
      guard !Task.isCancelled else { return }
      sized = true
    }
    while allowed < ((adjustIn ? [] : adjustRows(adjust)) + rows(visible)).reduce(0, +) {
      try? await Task.sleep(for: .milliseconds(16))
      guard !Task.isCancelled, model.opened == image else { return }
      allowed += first ? 1 : Self.rowsPerFrame
    }
    // modules made, shown or opened later go in at once
    allowed = .max
    // not before an image is open: with none there was nothing to fill,
    // and the first image's rows would all go in at once
    adjustIn = !adjust.isEmpty
  }

  private func open(_ r: InspectorSearch.Result) { state.open(r, in: model) }

  private var groups: InspectorState.Listed {
    state.groups(model, showHidden: showHidden, showHiddenModules: showHiddenModules)
  }

  private var visible: [ModuleState] { groups.modules }

  private var negadoctorOpen: Bool {
    guard isPresented, let m = model.modules.first(where: { $0.info.op == "negadoctor" && $0.info.instance == 0 })
    else { return false }
    return state.expanded.contains(m.id) && visible.contains { $0 === m }
  }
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
  /// asks for a new name for the instance
  let rename: (ModuleState) -> Void

  var body: some View {
    // the header is a row, not a section's header: a sidebar list gives a
    // section header its own disclosure chevron, shown on hover, which
    // pushed the header's buttons aside as it came and went, and lays the
    // header out wider than its row, so that its last button ran past the
    // panel's edge. a row keeps the rows' margins. no Section around
    // them either: an empty section header still added 13 pt per module
    Group {
      header
      // each settings row starts at the name, so that it is clear whose
      // they are. the trailing edge stays on the margin. a sidebar keeps
      // its rows' text to one line: at the narrowest inspector the indent
      // cut long names and reasons short, so they wrap instead
      if isExpanded {
        Group { settings }
          .padding(.leading, ModuleHeader.settingsIndent)
          .lineLimit(nil)
      }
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
          // shown in place, grayed out and saying why. disabled, which
          // VoiceOver reads as dimmed
          VStack(alignment: .leading, spacing: 2) {
            control.disabled(true)
            Text(why)
              .font(.caption)
              .foregroundStyle(.readableSecondary)
          }
        } else {
          control
        }
      }
      .modifier(SettingHighlight(on: highlighted == id))
    }
    if settingsLimit == nil, module.withoutControls > 0 {
      Text("\(module.withoutControls) more settings without controls yet")
        .font(.caption)
        .foregroundStyle(.readableSecondary)
    }
  }

  /// the switch and the name, then the disclosure, reset and the instance
  /// menu, each in its own slot (ModuleHeader.Slot)
  private var header: some View {
    let name = module.name
    return HStack(spacing: ModuleHeader.nameSpacing) {
      // the label stays, hidden, so VoiceOver says which module it is
      if !switchless {
        Toggle(name, isOn: Binding(
          get: { module.enabled },
          set: { model.setEnabled(module, $0) }))
        .toggleStyle(.checkbox)
        .labelsHidden()
        .frame(width: ModuleHeader.switchWidth)
        .tint(.neutralControl)
        .disabled(!module.info.canDisable)
        .help(module.info.canDisable ? "Turn the module on or off" : "This module is always on")
      }
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          // the size and weight a sidebar's section header has
          Text(name)
            .font(.subheadline.bold())
            .foregroundStyle(hiddenModule && grayed ? AnyShapeStyle(.readableTertiary)
                             : module.enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.readableSecondary))
            .accessibilityLabel(ModuleHeader.spokenName(name, modified: !atDefaults))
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
      // the three in one color, at 4.5:1 (SlotHighlight): in a row, not a
      // section's header, the instance menu's icon came out at 2.2:1. the
      // chevron's ink lies on the rows' trailing margin, its slot past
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
    .lineLimit(1)
    // the chevron and reset show while the pointer is anywhere on the row
    .modifier(HeaderHover())
    .modifier(SettingHighlight(on: highlighted == "\(module.id)/", vertical: 0))
    // about a section's gap above. a row is at least 32 pt, 4 pt of it
    // the list's own inset each side: without the bottom 4 pt, the gap
    // above came out of the room below. 3 pt of each now lie in the
    // slots, which are 22 pt to the header's 16: the button must not
    // reach past its row's layout, or its edges take no clicks
    .padding(.top, afterOpen ? 14 - Self.slotOverhang : 0)
    .padding(.bottom, afterOpen ? 4 - Self.slotOverhang : 0)
    .contextMenu { instanceActions }
    // VoiceOver reaches each control in the row; the header's actions
    // are offered on each of them too
    .accessibilityAction(named: isExpanded ? "Collapse" : "Expand") { disclose(!isExpanded, all: false) }
    .accessibilityAction(named: "Reset \(name)") { model.reset(module) }
    .accessibilityAction(named: "New Instance") { model.newInstance(of: module, duplicate: false) }
    .accessibilityAction(named: "Duplicate") { model.newInstance(of: module, duplicate: true) }
    .accessibilityAction(named: "Rename") { rename(module) }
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
      ResetButton(name: name, modified: !atDefaults) { model.reset(module) }
        .disabled(atDefaults)
        // hidden, not dimmed, with nothing to reset (UI principles); its
        // slot stays
        .opacity(atDefaults ? 0 : 1)
        .accessibilityHidden(atDefaults)
        .help(module.info.otherFields > 0
              ? "Reset the settings shown here to their defaults"
              : "Reset the module's settings to their defaults")
    case .more:
      // the hover fill drawn around the menu: a menu takes no button
      // style but its own, and shows no pressed state; the open menu is
      // its own
      MoreMenu { instanceActions }
        .help("New instance, duplicate, rename, move, delete, favorite or hide")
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
    withAnimation(.easeInOut(duration: 0.2)) { expand(open, all) }
  }

  /// the instance menu's items, in the header's menu and its context
  /// menu. what does not apply is dimmed, as menus do, not left out. up
  /// the list is later in the pipe
  @ViewBuilder private var instanceActions: some View {
    let busy = model.changingInstances
    Button("New Instance") { model.newInstance(of: module, duplicate: false) }
      .disabled(busy || !module.info.canMultiInstance)
    Button("Duplicate") { model.newInstance(of: module, duplicate: true) }
      .disabled(busy || !module.info.canMultiInstance)
    Button("Rename…") { rename(module) }
      .disabled(busy)
    Divider()
    Button("Move Up") { model.moveInstance(module, up: true) }
      .disabled(busy || !module.info.canMoveLater)
    Button("Move Down") { model.moveInstance(module, up: false) }
      .disabled(busy || !module.info.canMoveEarlier)
    Divider()
    Button("Delete") { model.deleteInstance(module) }
      .disabled(busy || module.instances < 2)
    Divider()
    // every instance of the module: both lists are kept by op. adding a
    // hidden module shows it again; hiding a favorite removes it
    Button(favorite ? "Remove from Favorites" : "Add to Favorites") {
      model.inspector.setFavorite(module.info.op, !favorite)
    }
    Button(hiddenModule ? "Show Module" : "Hide Module") {
      model.inspector.setHidden(module.info.op, !hiddenModule)
    }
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

  /// how far the square slots reach above and below the 16 pt the rest
  /// of the header is tall
  private static let slotOverhang = (ModuleHeader.slotWidth - 16) / 2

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

/// a module header's ⋯ menu, shown as its chevron is: while the row is
/// hovered or the menu has the keyboard focus (ModuleHeader.disclosureShown).
/// hidden, it keeps its slot and VoiceOver still reaches it
struct MoreMenu<Items: View>: View {
  @ViewBuilder let items: () -> Items
  @Environment(\.headerHovered) private var rowHovered
  @FocusState private var focused: Bool

  var body: some View {
    SlotHighlight(reveal: ModuleHeader.disclosureShown(rowHovered: rowHovered, focused: focused)) {
      Menu {
        items()
      } label: {
        Label("Instance", systemImage: "ellipsis.circle")
          .frame(width: ModuleHeader.slotWidth, height: ModuleHeader.slotWidth)
          .contentShape(.rect)
      }
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuIndicator(.hidden)
      .labelStyle(.iconOnly)
      .fixedSize()
      .focused($focused)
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
  /// the same for a sub-group's title, in the body font
  static let bodyCenter = NSFont.preferredFont(forTextStyle: .body).xHeight / 2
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
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let phase = ButtonHighlight.phase(hovered: hovered, pressed: pressed, enabled: isEnabled)
    content
      .opacity(ModuleHeader.disclosureShown(rowHovered: reveal, focused: false, highlighted: phase != .rest) ? 1 : 0)
      .frame(width: ModuleHeader.slotWidth, height: ModuleHeader.slotWidth)
      .foregroundStyle(ButtonHighlight.iconIsPrimary(phase) ? AnyShapeStyle(.primary)
                                                            : AnyShapeStyle(.readableSecondary))
      .background(
        RoundedRectangle(cornerRadius: ButtonHighlight.cornerRadius)
          .fill((colorScheme == .dark ? Color.white : .black).opacity(ButtonHighlight.fillAlpha(phase))))
      .contentShape(.rect)
      .onHover { hovered = $0 }
  }
}

/// whether the pointer is over a module header's row, for its chevron
/// and reset. kept here, not in the module's view, so that a change
/// redraws those alone and not the module's settings
private struct HeaderHover: ViewModifier {
  @State private var hovered = false

  func body(content: Content) -> some View {
    content
      .contentShape(.rect)
      .onHover { hovered = $0 }
      .environment(\.headerHovered, hovered)
  }
}

/// a module or setting the search opened, hidden or not, for a moment,
/// behind its row. on the row's content, not the list row's background,
/// so that a setting's starts at its indent, as the setting does. it
/// reaches 3 pt past the content on every side, as a module header's
/// 22 pt slots stand above and below its 16 pt checkbox and name, so that
/// it touches no text or control and the two highlights look alike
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

/// a group of settings in a module that opens and closes, with the
/// module headers' chevron. not a DisclosureGroup: one in the list gave
/// the outline room for disclosure triangles, and from then on every row
/// sat 9 pt further right
struct SettingsDisclosure<Leading: View, Content: View>: View {
  let title: String
  var help = ""
  @Binding var isExpanded: Bool
  /// false: the header alone, without a chevron, as when there is nothing
  /// to disclose
  var expandable = true
  /// a reset for what the group shows, in a module header's reset slot and
  /// shown as that is: on hover, while something is off its default. the
  /// dot after the title marks that, as a modified module's (F51)
  var reset: (() -> Void)? = nil
  var modified = false
  /// opened from the search a moment ago
  var highlighted = false
  /// before the title, as a module header's switch
  let leading: Leading
  @ViewBuilder let content: Content
  @Environment(\.isEnabled) private var isEnabled

  init(title: String, help: String = "", isExpanded: Binding<Bool>, expandable: Bool = true,
       reset: (() -> Void)? = nil, modified: Bool = false, highlighted: Bool = false,
       @ViewBuilder leading: () -> Leading, @ViewBuilder content: () -> Content) {
    self.title = title
    self.help = help
    _isExpanded = isExpanded
    self.expandable = expandable
    self.reset = reset
    self.modified = modified
    self.highlighted = highlighted
    self.leading = leading()
    self.content = content()
  }

  var body: some View {
    Group {
      if reset != nil {
        // hovering anywhere on the row shows the reset, as on a module's
        // header
        header.modifier(HeaderHover())
      } else {
        header
      }
      // wrapping, as a module's settings do (ModuleSection): a sidebar
      // keeps its rows' text to one line
      if expandable, isExpanded {
        Group { content }
          .padding(.leading, ModuleHeader.settingsIndent)
          .lineLimit(nil)
      }
    }
  }

  private var header: some View {
    HStack(spacing: 6) {
      leading
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        // in the setting names' colors (ReadableLabeledContentStyle): left
        // to the list, it faded to 3:1 while the window was inactive
        Text(title)
          .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.readableTertiary))
          .accessibilityLabel(ModuleHeader.spokenName(title, modified: reset != nil && modified))
          // Lightroom resets a panel's group on a double-click of its name
          .onTapGesture(count: 2) { if modified { reset?() } }
        if reset != nil, modified { ModifiedDot(center: ModifiedDot.bodyCenter) }
      }
      Spacer(minLength: 0)
      if let reset {
        // the module header's slots (ModuleHeader.Slot): reset, the
        // instance menu's, empty here, then the chevron
        HStack(spacing: ModuleHeader.spacing) {
          ResetButton(name: title, modified: modified, reset: reset)
            .disabled(!modified)
            // hidden, not dimmed, with nothing to reset; its slot stays
            .opacity(modified ? 1 : 0)
            .accessibilityHidden(!modified)
            .help("Reset these settings to their defaults")
            .frame(width: ModuleHeader.slotWidth)
          Color.clear.frame(width: ModuleHeader.slotWidth, height: 1)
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
extension SettingsDisclosure where Leading == EmptyView {
  init(title: String, help: String = "", isExpanded: Binding<Bool>, reset: (() -> Void)? = nil,
       modified: Bool = false, highlighted: Bool = false, @ViewBuilder content: () -> Content) {
    self.init(title: title, help: help, isExpanded: isExpanded, reset: reset, modified: modified,
              highlighted: highlighted, leading: { EmptyView() }, content: content)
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
  /// a slider's reset on a double-click of its name, as Lightroom's: one
  /// step of undo, which may set more than the field (an Adjust control)
  var reset: (() -> Void)? = nil
  let set: (Double) -> Void

  private var info: ParamField { field.info }
  private var title: String { label ?? DisplayText.sentence(info.label) }
  private var defaultValue: Double { display?.defaultValue ?? info.defaultValue }
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.sliderEditing) private var editing
  /// the slider's span while it is dragged: it would otherwise shrink under
  /// the pointer when a value beyond the everyday stretch is dragged back
  /// into it
  @State private var dragSpan: ClosedRange<Double>?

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
          LabeledContent {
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
          } label: {
            Text(label).modifier(ResetOnDoubleClick(reset: isEnabled ? reset : nil))
          }
          .readableLabel()
          // labeled for VoiceOver; the label shows above
          FieldSlider(field: field, label: label, range: range, display: display, center: center,
                      dragSpan: dragSpan, set: set, drag: drag)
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

  private func drag(_ started: Bool, _ span: ClosedRange<Double>) {
    dragSpan = started ? span : nil
    editing(started)
  }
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

/// the number field, in the units shown; commits the stored value
private struct FieldValue: View {
  let field: FieldState
  let label: String
  let format: ValueFormat
  let display: FieldDisplay?
  let commit: (Double) -> Void

  var body: some View {
    ValueField(label: label, value: display?.shown(field.value) ?? field.value, format: format) {
      commit(display?.stored($0) ?? $0)
    }
  }
}

/// the slider, over the span the value calls for
private struct FieldSlider: View {
  let field: FieldState
  let label: String
  let range: SliderRange
  let display: FieldDisplay?
  let center: Double?
  /// the span the drag started with, kept while it lasts
  let dragSpan: ClosedRange<Double>?
  let set: (Double) -> Void
  let drag: (Bool, ClosedRange<Double>) -> Void

  var body: some View {
    let span = dragSpan ?? range.span(showing: field.value)
    let binding = Binding(get: { field.value }, set: set)
    if let center {
      let slider = CenteredSlider(center: center)
      Slider(value: Binding(get: { slider.position(of: field.value, in: span) },
                            set: { set(slider.value(at: $0, in: span)) }),
             in: -1...1) { Text(label) } onEditingChanged: { drag($0, span) }
    } else if field.info.kind == .int, let step = SliderStops.step(for: span) {
      Slider(value: binding, in: span, step: step) { Text(label) } onEditingChanged: { drag($0, span) }
    } else if field.info.kind == .int {
      Slider(value: Binding(get: { field.value }, set: { set(SliderStops.snap($0, in: span)) }),
             in: span) { Text(label) } onEditingChanged: { drag($0, span) }
    } else if let display, display.scale < 0 {
      // shown the other way around: the slider moves with the
      // number, as darktable reverses it (bauhaus.c:3868)
      let lo = display.shown(span.upperBound), hi = display.shown(span.lowerBound)
      Slider(value: Binding(get: { display.shown(field.value) }, set: { set(display.stored($0)) }),
             in: lo...hi) { Text(label) } onEditingChanged: { drag($0, span) }
    } else {
      Slider(value: binding, in: span) { Text(label) } onEditingChanged: { drag($0, span) }
    }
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

/// a setting's reset on a double-click of its name, as Lightroom resets a
/// slider. none: the name takes no clicks
struct ResetOnDoubleClick: ViewModifier {
  let reset: (() -> Void)?

  func body(content: Content) -> some View {
    if let reset {
      content
        .contentShape(.rect)
        .onTapGesture(count: 2, perform: reset)
        .accessibilityAction(named: "Reset", reset)
    } else {
      content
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
  /// the text typed, until the value it commits arrives; nil: the field
  /// shows the value. formatted in the body, not copied into state on
  /// each change: during a drag that was a second update a tick
  @State private var edit: String?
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
    TextField(label, text: Binding(get: { edit ?? format.format(value) }, set: { edit = $0 }))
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
        }
      }
      // Esc puts back the value an edit replaced, as Esc does in the
      // search field; in an unedited field it leaves it, so that keys
      // reach the canvas's shortcuts (J) again
      .onExitCommand {
        if let edit, edit != format.format(value) { self.edit = nil } else { focused = false }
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
        if edit != nil { edit = nil }
        // changed from elsewhere while being typed in: the edit ends. the
        // field editor took the new text for typing, which a second ⌘Z
        // put back and leaving the field then committed as a new value;
        // ending the edit drops its undo
        if focused && !committing { focused = false }
        if committing { committing = false }
      }
  }

  private func apply() {
    let typed: Double
    do {
      guard let typedText = edit, let edited = try format.edited(typedText, from: value) else { return }
      typed = edited
    } catch {
      // not a number: refused whole, as AppKit's formatters refuse one,
      // with the beep and the value shown again
      Refusal.beep()
      edit = nil
      return
    }
    // `value` is still the old one here; a clamped value arrives through
    // onChange
    edit = format.format(typed)
    committing = true
    if !commit(typed) {
      // a number the setting cannot take: the same beep
      Refusal.beep()
      edit = nil
      committing = false
    }
  }
}

/// the beep for a typed value that is refused, counted for the automation
/// channel's state, since a test cannot hear it
@MainActor enum Refusal {
  private(set) static var beeps = 0

  static func beep() {
    beeps += 1
    NSSound.beep()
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
    let type = module.fields.first { $0.info.name == slot.typeField }.flatMap { $0.value.integer() }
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
    Button(turn.title, systemImage: turn.symbol) { model.turn(turn) }
      .labelStyle(.iconOnly)
      .help(turn.title)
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
      item(.rotateLeft).keyboardShortcut("l")
      item(.rotateRight).keyboardShortcut("r")
      item(.flipHorizontal)
      item(.flipVertical)
      Divider()
      // Lightroom's key for its crop tool, with a checkmark while the mode
      // is on. a plain key, so it does not reach the menu while a text
      // field is being typed in. ⌘R turns the image, which the crop
      // pane does too: the two are related
      Toggle("Crop", isOn: Binding(get: { model.cropping }, set: { _ in model.toggleCrop() }))
        .keyboardShortcut("r", modifiers: [])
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
          .keyboardShortcut("o", modifiers: [])
          .disabled(!model.cropping)
      }
      Button("Swap Crop Orientation") { model.swapCropOrientation() }
        .keyboardShortcut("x", modifiers: [])
        .disabled(!model.canSwapCropOrientation)
    }
  }

  private func item(_ turn: Orientation.Turn) -> some View {
    Button(turn.title) { model.turn(turn) }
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
        .keyboardShortcut(".", modifiers: [.command, .shift])
      // the modules hidden from their ⋯ menus, grayed out. ⇧⌘, sits next
      // to Hidden Settings' ⇧⌘. and clashes with nothing (⌘, is Settings)
      Toggle("Show Hidden Modules", isOn: $showHiddenModules)
        .keyboardShortcut(",", modifiers: [.command, .shift])
    }
  }
}

extension EnvironmentValues {
  /// a slider's drag starts (true) or ends: what it changes in between is
  /// one step of undo
  @Entry var sliderEditing: (Bool) -> Void = { _ in }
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
    guard focusRequested, let field = field as? PanelSearchField else { return }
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

