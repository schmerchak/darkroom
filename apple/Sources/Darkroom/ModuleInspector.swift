import DarktableKit
import Observation
import SwiftUI

// one observable object per module and per field: an edit then redraws its
// own control, not the whole inspector, which at 120 Hz cost the main
// thread more than a frame per edit
@MainActor @Observable
final class ModuleState: Identifiable {
  let info: ModuleInfo
  var enabled: Bool
  let fields: [FieldState]
  /// text params by name: colorout's ICC file name, for one
  var texts: [String: String]
  nonisolated var id: String { info.id }

  init(_ info: ModuleInfo) {
    self.info = info
    enabled = info.enabled
    fields = info.fields.map(FieldState.init)
    texts = Dictionary(uniqueKeysWithValues: info.textFields.map { ($0.name, $0.value) })
  }

  var atDefaults: Bool {
    fields.allSatisfy { $0.value == $0.info.defaultValue }
      && info.textFields.allSatisfy { texts[$0.name] == $0.defaultValue }
  }

  /// settings the inspector has no control for yet
  var withoutControls: Int {
    info.otherFields + info.textFields.filter { !Self.textControls.contains("\(info.op).\($0.name)") }.count
  }

  /// text params a hand-made control edits
  private static let textControls: Set<String> = ["colorout.filename"]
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
  @State private var searching = false
  @State private var showAll = false
  @State private var expanded: Set<String> = ["exposure#0"]

  var body: some View {
    VStack(spacing: 0) {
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
        ForEach(visible) { module in
          ModuleSection(model: model, module: module, isExpanded: expandedBinding(module.id))
        }
      }
      .listStyle(.sidebar)
    }
    .searchable(text: $filter, isPresented: $searching, placement: .sidebar, prompt: "Modules")
    // the search field stays in the toolbar while the inspector is hidden:
    // starting a search shows it. on focus, not on typing: showing it from
    // onChange(of: filter) hung the main thread laying out list rows
    .onChange(of: searching) { if searching { isPresented = true } }
    .overlay {
      if model.modules.isEmpty {
        ContentUnavailableView("No Image", systemImage: "camera.aperture")
      } else if visible.isEmpty {
        ContentUnavailableView.search(text: filter)
      }
    }
  }

  // the last applied module on top, as the image reads from the output back
  private var visible: [ModuleState] {
    model.modules.reversed().filter { s in
      let m = s.info
      // the engine edits a module's first instance only, so far
      guard m.instance == 0, !m.hidden, !m.deprecated,
            m.otherFields > 0 || !m.textFields.isEmpty || hasSettings(m)
      else { return false }
      if !filter.isEmpty { return m.name.localizedCaseInsensitiveContains(filter) }
      return showAll || s.enabled
    }
  }

  // from the values the image opened with: reading the live ones here would
  // redraw the whole list on every edit. no rule yet hides all of a
  // module's settings by value, only by image or for good
  private func hasSettings(_ m: ModuleInfo) -> Bool {
    let values = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    return !ParamRules.visibleFields(of: m, values: values, image: model.image, pipe: model.pipe).isEmpty
  }

  private func expandedBinding(_ id: String) -> Binding<Bool> {
    Binding(
      get: { expanded.contains(id) || !filter.isEmpty },
      set: { if $0 { expanded.insert(id) } else { expanded.remove(id) } })
  }
}

struct ModuleSection: View {
  let model: EditorModel
  let module: ModuleState
  @Binding var isExpanded: Bool

  var body: some View {
    Section(isExpanded: $isExpanded) {
      // settings that do not apply, given the others and the image, are
      // left out, as darktable's own modules hide them
      if module.info.op == "colorout" { ExportProfilePicker(model: model, module: module) }
      let values = Dictionary(uniqueKeysWithValues: module.fields.map { ($0.info.name, $0.value) })
      let shown = Set(ParamRules.visibleFields(of: module.info, values: values, image: model.image, pipe: model.pipe).map(\.name))
      // and those that do nothing as things stand are grayed out
      let disabled = ParamRules.disabledFields(of: module.info, values: values, image: model.image, pipe: model.pipe)
      ForEach(module.fields.filter { shown.contains($0.info.name) }) { field in
        FieldControl(
          field: field,
          options: ParamRules.options(of: field.info, in: module.info, values: values, image: model.image, pipe: model.pipe)
        ) { model.set(module, field, value: $0) }
        // dimmed by the system, which VoiceOver reads as "dimmed"
        .disabled(disabled.contains(field.info.name))
      }
      if module.withoutControls > 0 {
        Text("\(module.withoutControls) more settings without controls yet")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    } header: {
      // the switch leads: a sidebar list keeps the trailing edge for its
      // disclosure chevron
      let name = DisplayText.sentence(module.info.name)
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
        Spacer()
        Button("Reset \(name)", systemImage: "arrow.counterclockwise") { model.reset(module) }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .disabled(module.atDefaults)
          .help(module.info.otherFields > 0
                ? "Reset the settings shown here to their defaults"
                : "Reset the module's settings to their defaults")
      }
      // the list merges the header into one element, the checkbox, and
      // VoiceOver cannot reach the button inside it: offer it as an action
      .accessibilityAction(named: "Reset \(name)") { model.reset(module) }
    }
  }
}

/// one parameter, as the control its kind calls for
struct FieldControl: View {
  let field: FieldState
  /// for a menu: the choices that apply
  let options: [ParamField.Option]
  let set: (Double) -> Void

  private var info: ParamField { field.info }
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    control
      // a disabled slider loses its fill, but its label, value and knob
      // kept full contrast and read as live. faded as a whole, as gray as
      // the rest of the inspector
      .opacity(isEnabled ? 1 : 0.45)
      .contextMenu {
        // hidden, not dimmed, when there is nothing to reset
        if field.value != info.defaultValue {
          Button("Reset to Default") { set(info.defaultValue) }
        }
      }
  }

  @ViewBuilder private var control: some View {
    let binding = Binding(get: { field.value }, set: set)
    switch info.kind {
    case .toggle:
      Toggle(DisplayText.sentence(info.label), isOn: Binding(
        get: { field.value != 0 }, set: { set($0 ? 1 : 0) }))
      .tint(.neutralControl)
    case .choice:
      Picker(DisplayText.sentence(info.label), selection: Binding(
        get: { Int(field.value) }, set: { set(Double($0)) })) {
        ForEach(options, id: \.value) { Text(DisplayText.sentence($0.label)).tag($0.value) }
      }
    case .float, .int:
      if let range = sliderRange {
        let label = DisplayText.sentence(info.label)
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
            if info.kind == .int {
              Slider(value: binding, in: range, step: 1) { Text(label) }
            } else {
              Slider(value: binding, in: range) { Text(label) }
            }
          }
          .labelsHidden()
          // not on the pop-ups: tinted, their text looked disabled
          .tint(.neutralControl)
        }
      } else {
        let label = DisplayText.sentence(info.label)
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

  var body: some View {
    TextField(label, text: $text)
      .labelsHidden()
      .accessibilityLabel(label)
      .monospacedDigit()
      .multilineTextAlignment(.trailing)
      .focused($focused)
      .onSubmit(apply)
      .onChange(of: focused) { if !focused { apply() } }
      // the slider, resets, and clamping change the value under the field
      .onChange(of: value, initial: true) { text = format.format(value) }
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
    commit(typed)
  }
}

/// colorout's profile: a type and, for an ICC file, its name, chosen
/// together from darktable's export list. darktable's own control is the
/// same menu (colorout.c, gui_init)
struct ExportProfilePicker: View {
  let model: EditorModel
  let module: ModuleState

  var body: some View {
    let type = module.fields.first { $0.info.name == "type" }.map { Int($0.value) }
    let selected = type.flatMap {
      ColorProfile.selected(in: model.outputProfiles, type: $0, filename: module.texts["filename"] ?? "")
    }
    Picker("Export profile", selection: Binding(
      get: { selected },
      set: { if let profile = $0 { model.setExportProfile(module, profile) } })) {
      ForEach(model.outputProfiles) { Text(DisplayText.sentence($0.name)).tag(Optional($0)) }
      // an ICC file that is no longer installed
      if selected == nil {
        Text(module.texts["filename"].flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown profile")
          .tag(ColorProfile?.none)
      }
    }
    // it does not change the view: darktable shows the image in the
    // display's profile and uses this one for export (colorout.c,
    // _request_output)
    .help("The profile exported images are converted to. The image here is shown in the display's profile.")
  }
}
