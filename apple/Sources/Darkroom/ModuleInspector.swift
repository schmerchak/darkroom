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

  /// a scalar or an array's element, by name
  func field(named name: String) -> FieldState? {
    byName[name]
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

/// every module's settings, with controls generated from darktable's
/// description of its parameters
struct ModuleInspector: View {
  @Bindable var model: EditorModel
  /// the inspector is showing
  @Binding var isPresented: Bool
  @State private var filter = ""
  @State private var showAll = false
  @State private var expanded: Set<String> = ["exposure#0"]
  /// modules opened or closed by hand during a search, and for which search
  @State private var searchToggled: (filter: String, ids: Set<String>) = ("", [])
  @AppStorage(HiddenSettings.key) private var showHidden = false
  /// the instance being renamed, and the name typed so far
  @State private var renaming: ModuleState?
  @State private var newName = ""

  var body: some View {
    VStack(spacing: 0) {
      // in the panel it filters, as a sidebar's filter field is, not in the
      // window's toolbar
      SearchField(text: $filter, prompt: "Modules and settings", focus: $model.findRequested)
        .padding(.horizontal)
        .padding(.top, 8)
      Picker("Show", selection: $showAll) {
        Text("Active").tag(false)
        Text("All").tag(true)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .tint(.neutralSelection)
      .padding(.horizontal)
      .padding(.vertical, 8)

      // a List, not a Form: it lays out only the rows on screen, where a
      // Form re-laid out every module on each edit
      List {
        ForEach(visible, id: \.module.id) { module, match in
          ModuleSection(model: model, module: module, showHidden: showHidden, match: match,
                        isExpanded: expandedBinding(module.id, match: match)) { renaming in
            newName = renaming.label.named ? renaming.label.suffix ?? "" : ""
            self.renaming = renaming
          }
        }
      }
      .listStyle(.sidebar)
      .environment(\.sliderEditing) { [model] in model.dragging($0) }
    }
    // negadoctor's picked areas show on the canvas while it is open
    .onChange(of: negadoctorOpen, initial: true) { model.showsPickedAreas = negadoctorOpen }
    // a new instance opens, to be set up
    .onChange(of: model.openedInstance) {
      guard let id = model.openedInstance else { return }
      expanded.insert(id)
      model.openedInstance = nil
    }
    // a sheet, not an alert: an alert's text field did not take the focus
    .sheet(item: $renaming) { module in
      RenameSheet(title: module.title, name: $newName) { model.renameInstance(module, to: newName) }
    }
    .overlay {
      if model.modules.isEmpty {
        ContentUnavailableView("No Image", systemImage: "camera.aperture")
      } else if visible.isEmpty {
        ContentUnavailableView.search(text: filter)
      }
    }
  }

  // the last applied module on top, as the image reads from the output back
  private var visible: [(module: ModuleState, match: InspectorSearch.Match?)] {
    let found = model.modules.reversed().compactMap { s -> (module: ModuleState, match: InspectorSearch.Match?)? in
      let m = s.info
      guard !m.hidden, !m.deprecated else { return nil }
      let fields = controlled(m)
      // spektrafilm's film menus and data status, white balance's menu
      // and sliders, and orientation's buttons are controls of their own
      let hasSettings = m.otherFields > 0 || !m.textFields.isEmpty || m.op == "spektrafilm" || m.op == "temperature"
        || m.op == "flip"
        || fields.contains { showHidden || $0.visibility == .shown }
      if !filter.isEmpty {
        // a setting found by name shows even while hidden, so a search
        // never misses one
        let match = InspectorSearch.match(filter, module: s.label.searchable(m.name), settings: fields.map {
          ($0.field.name, ParamRules.label(of: $0.field, op: m.op))
        }, nameCounts: hasSettings)
        return match.map { (s, $0) }
      }
      return hasSettings && (showAll || s.enabled) ? (s, nil) : nil
    }
    guard !filter.isEmpty else { return found }
    var matches = found.map(\.match)
    InspectorSearch.limitOpen(&matches, active: found.map(\.module.enabled))
    return zip(found, matches).map { ($0.module, $1) }
  }

  // the settings with a control, from the values the image opened with:
  // reading the live ones here would redraw the whole list on every edit.
  // no rule yet hides all of a module's settings by value, only by image
  // or for good
  private func controlled(_ m: ModuleInfo) -> [(field: ParamField, visibility: ParamRules.Visibility)] {
    let values = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    return ParamRules.fieldVisibility(of: m, values: values, image: model.image, pipe: model.pipe,
                                      film: model.film)
      .filter { $0.visibility != .never }
  }

  private var negadoctorOpen: Bool {
    guard isPresented, let m = model.modules.first(where: { $0.info.op == "negadoctor" && $0.info.instance == 0 })
    else { return false }
    guard let entry = visible.first(where: { $0.module === m }) else { return false }
    return expandedBinding(m.id, match: entry.match).wrappedValue
  }

  /// outside a search, as left by hand. in one, open where a setting was
  /// found, unless opened or closed by hand since the search changed
  private func expandedBinding(_ id: String, match: InspectorSearch.Match?) -> Binding<Bool> {
    guard let match else {
      return Binding(
        get: { expanded.contains(id) },
        set: { if $0 { expanded.insert(id) } else { expanded.remove(id) } })
    }
    let filter = filter
    return Binding(
      get: { match.expands != (searchToggled.filter == filter && searchToggled.ids.contains(id)) },
      set: { open in
        var ids = searchToggled.filter == filter ? searchToggled.ids : []
        if open == match.expands { ids.remove(id) } else { ids.insert(id) }
        searchToggled = (filter, ids)
      })
  }
}

struct ModuleSection: View {
  let model: EditorModel
  let module: ModuleState
  /// View > Show Hidden Settings is on
  let showHidden: Bool
  /// how a search found it; nil outside a search
  let match: InspectorSearch.Match?
  @Binding var isExpanded: Bool
  /// asks for a new name for the instance
  let rename: (ModuleState) -> Void

  /// a search found settings, not the module: only they are shown
  private var onlyFound: Bool { match.map { !$0.showsEverything } ?? false }

  var body: some View {
    Section(isExpanded: $isExpanded) {
      if !onlyFound { handMade }
      // settings that do not apply, given the others and the image, are
      // left out, as darktable's own modules hide them
      let values = Dictionary(uniqueKeysWithValues: module.fields.map { ($0.info.name, $0.value) })
      let others = model.others(consultedBy: module.info.op)
      let visibility = Dictionary(uniqueKeysWithValues: ParamRules.fieldVisibility(
        of: module.info, values: values, image: model.image, pipe: model.pipe, others: others,
        film: module.info.op == "spektrafilm" ? model.film : nil
      ).map { ($0.field.name, $0.visibility) })
      // the hidden settings say this themselves when shown
      if !showHidden, !onlyFound, let note = ParamRules.note(of: module.info, image: model.image, others: others) {
        Text(note)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      let shown = module.fields.filter {
        (match?.shows($0.info.name) ?? true) && reason(visibility[$0.info.name], $0.info) != nil
      }
      ForEach(ParamRules.ordered(shown, op: module.info.op, name: \.info.name)) { field in
        let control = FieldControl(
          field: field,
          options: ParamRules.options(of: field.info, in: module.info, values: values, image: model.image,
                                      pipe: model.pipe, others: others),
          label: ParamRules.label(of: field.info, op: module.info.op)
        ) { model.set(module, field, value: $0) }
        if let why = reason(visibility[field.info.name], field.info), !why.isEmpty {
          // shown in place, grayed out and saying why. disabled, which
          // VoiceOver reads as dimmed
          VStack(alignment: .leading, spacing: 2) {
            control.disabled(true)
            Text(why)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        } else {
          control
        }
      }
      if module.withoutControls > 0, !onlyFound {
        Text("\(module.withoutControls) more settings without controls yet")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    } header: {
      // the switch leads: a sidebar list keeps the trailing edge for its
      // disclosure chevron
      let name = module.name
      HStack(spacing: 6) {
        // the label stays, hidden, so VoiceOver says which module it is
        Toggle(name, isOn: Binding(
          get: { module.enabled },
          set: { model.setEnabled(module, $0) }))
        .toggleStyle(.checkbox)
        .labelsHidden()
        .tint(.neutralControl)
        .disabled(!module.info.canDisable)
        .help(module.info.canDisable ? "Turn the module on or off" : "This module is always on")
        Text(name)
          .foregroundStyle(module.enabled ? .primary : .secondary)
        // a name given by hand stands for the module's: which one it is
        // follows, quieter
        if module.label.named {
          Text(DisplayText.sentence(module.info.name))
            .foregroundStyle(.tertiary)
        }
        Spacer()
        Menu {
          instanceActions
        } label: {
          Label("Instance", systemImage: "ellipsis.circle")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .labelStyle(.iconOnly)
        .fixedSize()
        .help("New instance, duplicate, rename, move or delete")
        Button("Reset \(name)", systemImage: "arrow.counterclockwise") { model.reset(module) }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .disabled(module.atDefaults)
          .help(module.info.otherFields > 0
                ? "Reset the settings shown here to their defaults"
                : "Reset the module's settings to their defaults")
      }
      .contextMenu { instanceActions }
      // the list merges the header into one element, the checkbox, and
      // VoiceOver cannot reach the buttons inside it: offer them as actions
      .accessibilityAction(named: "Reset \(name)") { model.reset(module) }
      .accessibilityAction(named: "New Instance") { model.newInstance(of: module, duplicate: false) }
      .accessibilityAction(named: "Duplicate") { model.newInstance(of: module, duplicate: true) }
      .accessibilityAction(named: "Rename") { rename(module) }
      .accessibilityAction(named: "Delete") { model.deleteInstance(module) }
    }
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
    if let layout = CurveLayout.of(module.info.op) {
      CurveControls(model: model, module: module, layout: layout)
    }
  }

  /// nil to leave the field out, "" to show it, otherwise why it is
  /// hidden: shown that way with Show Hidden Settings, or found by a search
  private func reason(_ visibility: ParamRules.Visibility?, _ field: ParamField) -> String? {
    switch visibility ?? .shown {
    case .shown: ""
    case .hidden(let why): showHidden || match?.settings.contains(field.name) == true ? why : nil
    case .never: nil
    }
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
        .foregroundStyle(.secondary)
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
  /// for a menu: the choices that apply
  let options: [ParamField.Option]
  /// a hand-made control's own name for it, instead of darktable's
  var label: String? = nil
  let set: (Double) -> Void

  private var info: ParamField { field.info }
  private var title: String { label ?? DisplayText.sentence(info.label) }
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.sliderEditing) private var editing

  var body: some View {
    control
      // a disabled slider loses its fill, but its label, value and knob
      // kept full contrast and read as live. faded as a whole
      .opacity(isEnabled ? 1 : 0.45)
      .contextMenu {
        // hidden, not dimmed, when there is nothing to reset
        if isEnabled, field.value != info.defaultValue {
          Button("Reset to Default") { set(info.defaultValue) }
        }
      }
  }

  @ViewBuilder private var control: some View {
    let binding = Binding(get: { field.value }, set: set)
    switch info.kind {
    case .toggle:
      Toggle(title, isOn: Binding(
        get: { field.value != 0 }, set: { set($0 ? 1 : 0) }))
      .tint(.neutralControl)
    case .choice:
      Picker(title, selection: Binding(
        get: { Int(field.value) }, set: { set(Double($0)) })) {
        ForEach(options, id: \.value) { Text(DisplayText.sentence($0.label)).tag($0.value) }
      }
    case .float, .int:
      if let range = sliderRange {
        let label = title
        VStack(alignment: .leading, spacing: 2) {
          LabeledContent(label) {
            // an exact value is typed here; the slider is for feel. typed
            // values are clamped: the slider's range is the parameter's
            ValueField(label: label, value: field.value, format: format) {
              set(min(max($0, range.lowerBound), range.upperBound))
            }
            .frame(width: 64)
          }
          // labeled for VoiceOver; the label shows above
          Group {
            if info.kind == .int, let step = SliderStops.step(for: range) {
              Slider(value: binding, in: range, step: step) { Text(label) } onEditingChanged: { editing($0) }
            } else if info.kind == .int {
              Slider(value: Binding(get: { field.value }, set: { set(SliderStops.snap($0, in: range)) }),
                     in: range) { Text(label) } onEditingChanged: { editing($0) }
            } else {
              Slider(value: binding, in: range) { Text(label) } onEditingChanged: { editing($0) }
            }
          }
          .labelsHidden()
          // not on the pop-ups: tinted, their text looked disabled
          .tint(.neutralControl)
        }
      } else {
        let label = title
        LabeledContent(label) {
          ValueField(label: label, value: field.value, format: format, commit: set)
            .frame(maxWidth: 80)
        }
      }
    }
  }

  private var format: ValueFormat { ValueFormat(fractionLength: info.kind == .int ? 0 : 2) }

  // fields without a declared range get their type's full range, which no
  // slider can use
  private var sliderRange: ClosedRange<Double>? {
    guard let lo = info.min, let hi = info.max, lo < hi, hi - lo <= 1e6 else { return nil }
    return lo...hi
  }
}

/// a number to type. it commits only text that was edited: it shows the
/// value rounded, and a TextField bound to the value wrote that rounding
/// back when it merely lost focus
struct ValueField: View {
  let label: String
  let value: Double
  let format: ValueFormat
  let commit: (Double) -> Void
  @State private var text = ""
  @FocusState private var focused: Bool
  /// the value is changing because this field committed it
  @State private var committing = false

  var body: some View {
    TextField(label, text: $text)
      .labelsHidden()
      .accessibilityLabel(label)
      .monospacedDigit()
      .multilineTextAlignment(.trailing)
      .focused($focused)
      .onSubmit(apply)
      // a commit that left the value as it was changes nothing to clear
      // the flag
      .onChange(of: focused) { if focused { committing = false } else { apply() } }
      // the slider, resets, undo, and clamping change the value under the
      // field
      .onChange(of: value, initial: true) {
        text = format.format(value)
        // changed from elsewhere while being typed in: the edit ends. the
        // field editor took the new text for typing, which a second ⌘Z
        // put back and leaving the field then committed as a new value;
        // ending the edit drops its undo
        if focused && !committing { focused = false }
        committing = false
      }
  }

  private func apply() {
    guard let typed = format.edited(text, from: value) else {
      // unedited, or a typo: show the value again
      text = format.format(value)
      return
    }
    // `value` is still the old one here; a clamped value arrives through
    // onChange
    text = format.format(typed)
    committing = true
    commit(typed)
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
    let type = module.fields.first { $0.info.name == slot.typeField }.map { Int($0.value) }
    let file = module.texts[slot.fileField] ?? ""
    let selected = type.flatMap { ColorProfile.selected(in: profiles, type: $0, filename: file) }
    Picker(slot.label, selection: Binding(
      get: { selected },
      set: { if let profile = $0 { model.setProfile(module, slot, profile) } })) {
      ForEach(profiles) { Text(DisplayText.sentence($0.name)).tag(Optional($0)) }
      // an ICC file that is no longer installed, or a list still loading
      if selected == nil {
        Text(file.isEmpty ? "Unknown profile" : file).tag(ColorProfile?.none)
      }
    }
    .help(slot.help)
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
    }
  }

  private func item(_ turn: Orientation.Turn) -> some View {
    Button(turn.title) { model.turn(turn) }
      .disabled(!model.canTurn)
  }
}

struct HiddenSettingsCommands: Commands {
  @AppStorage(HiddenSettings.key) private var showHidden = false

  var body: some Commands {
    CommandGroup(after: .sidebar) {
      // a checkmark shows it is on: "Hide Hidden Settings" read badly.
      // Finder's shortcut for its hidden files
      Toggle("Show Hidden Settings", isOn: $showHidden)
        .keyboardShortcut(".", modifiers: [.command, .shift])
    }
  }
}

extension EnvironmentValues {
  /// a slider's drag starts (true) or ends: what it changes in between is
  /// one step of undo
  @Entry var sliderEditing: (Bool) -> Void = { _ in }
}

/// AppKit's search field: SwiftUI's own goes only in a toolbar or a
/// navigation bar. Esc clears it, as in every search field
struct SearchField: NSViewRepresentable {
  @Binding var text: String
  let prompt: String
  /// set to take the keyboard focus; cleared once taken
  @Binding var focus: Bool

  func makeNSView(context: Context) -> NSSearchField {
    let field = PanelSearchField()
    field.placeholderString = prompt
    // each keystroke filters, and so does the clear button
    field.sendsSearchStringImmediately = true
    field.target = context.coordinator
    field.action = #selector(Coordinator.changed(_:))
    return field
  }

  func updateNSView(_ field: NSSearchField, context: Context) {
    context.coordinator.parent = self
    if field.stringValue != text { field.stringValue = text }
    guard focus else { return }
    // shown by the same request: it has no window until the next pass
    DispatchQueue.main.async {
      field.refusesFirstResponder = false
      if field.window?.makeFirstResponder(field) == true { focus = false }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  @MainActor final class Coordinator: NSObject {
    var parent: SearchField
    init(_ parent: SearchField) { self.parent = parent }
    @objc func changed(_ sender: NSSearchField) { parent.text = sender.stringValue }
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

  override func textDidEndEditing(_ notification: Notification) {
    super.textDidEndEditing(notification)
    refusesFirstResponder = true
  }
}
