import DarktableKit
import SwiftUI

extension EditorModel {
  /// the modules as Adjust's rules read them, each switch as it is now.
  /// `live`: with the values of the modules its controls use and consult
  /// as they are now; otherwise as the image opened with them, as the
  /// list's own groups read them (a live read there redrew the whole
  /// inspector on each edit)
  func adjustModules(live: Bool) -> [ModuleInfo] {
    let read = live ? Self.adjustReads : []
    return modules.map { m in
      var info = m.info
      info.enabled = m.enabled
      if read.contains(info.op) {
        info.fields = m.fields.map { f in
          var field = f.info
          field.value = f.value
          return field
        }
      }
      return info
    }
  }

  /// the ops the panel's controls set under any tone mapper, and those
  /// their rules consult
  private static let adjustReads: Set<String> = {
    let used = Set(Adjust.inPanel.flatMap { control in
      ([nil] + Adjust.ToneMapper.allCases).compactMap { Adjust.backing(of: control, toneMapper: $0)?.op }
    })
    return used.union(used.flatMap { ParamRules.consulted(by: $0) })
  }()

  /// whether a control shows, and why not
  func adjustVisibility(_ control: Adjust.Control, in modules: [ModuleInfo]) -> ParamRules.Visibility {
    // white balance's controls need the camera's matrices; temperature
    // and tint need them to convert (WhiteBalanceControls)
    if control.group == .whiteBalance {
      guard let wb = whiteBalance else { return .hidden(because: "Needs a raw file's white balance.") }
      if control != .whiteBalancePreset, !wb.convertible {
        return .hidden(because: "This camera's colors can't be given as a temperature.")
      }
    }
    return Adjust.visibility(of: control, in: modules, image: image, film: film)
  }

  /// the instance a control reads and writes
  func adjustModule(_ control: Adjust.Control, in modules: [ModuleInfo]) -> ModuleState? {
    guard let info = Adjust.module(for: control, in: modules, film: film) else { return nil }
    return self.modules.first { $0.id == info.id }
  }

  /// a slider or switch of the panel set to a value of its parameter: as
  /// the module's own row sets it, the step named for the control. false
  /// if the control is no plain number or switch, or its module is missing
  @discardableResult
  func setAdjust(_ control: Adjust.Control, value: Double) -> Bool {
    let infos = adjustModules(live: true)
    guard let backing = Adjust.backing(of: control, toneMapper: Adjust.toneMapper(in: infos, film: film)),
          let name = backing.rowField,
          let module = adjustModule(control, in: infos), let field = module.field(named: name) else { return false }
    // held to the parameter's limits, as a slider or a typed value is
    let held = min(max(value, field.info.min ?? value), field.info.max ?? value)
    set(module, field, value: held, action: control.undoName)
    return true
  }
}

/// a control of the Adjust panel as things stand: the instance it acts on,
/// the parameter a slider sets and how it is shown, and whether it shows
struct AdjustEntry: Equatable {
  /// the module instance's id; nil when it is missing
  let module: String?
  /// a slider's parameter, under the tone mapper that is on
  var field: String?
  /// the slider shown as the module's row shows it: its units, span and
  /// limits, which some modules work out from their other settings
  var display: FieldDisplay?
  var range: SliderRange?
  let visibility: ParamRules.Visibility
}

extension EditorModel {
  /// each control of the panel as things stand. the panel reads it through
  /// adjustLayout, which watches the settings this reads in its place: read
  /// by the panel, every tick of an exposure drag redrew it (F73)
  func adjustEntries() -> [Adjust.Control: AdjustEntry] {
    guard !modules.isEmpty else { return [:] }
    let infos = adjustModules(live: true)
    let mapper = Adjust.toneMapper(in: infos, film: film)
    return Dictionary(uniqueKeysWithValues: Adjust.inPanel.map { control in
      let instance = Adjust.module(for: control, in: infos, film: film)
      var entry = AdjustEntry(module: instance?.id, visibility: adjustVisibility(control, in: infos))
      if let instance, let name = Adjust.backing(of: control, toneMapper: mapper)?.rowField,
         let field = instance.fields.first(where: { $0.name == name }) {
        let values = Dictionary(instance.fields.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a })
        entry.field = name
        entry.display = Adjust.display(of: control, field: field, op: instance.op, values: values, toneMapper: mapper)
        entry.range = ParamRules.sliderRange(of: field, op: instance.op, values: values)
      }
      return (control, entry)
    })
  }
}

extension InspectorState {
  /// the panel's sub-groups as listed, with the controls each shows, or
  /// grays out with Show Hidden Settings. `live`: see adjustModules
  func adjust(_ model: EditorModel, showHidden: Bool, live: Bool) -> [Adjust.Listed] {
    guard !model.modules.isEmpty else { return [] }
    let modules = model.adjustModules(live: live)
    return adjust(showHidden: showHidden) { model.adjustVisibility($0, in: modules) }
  }

  /// the same, from each control's visibility
  func adjust(showHidden: Bool, _ visibility: (Adjust.Control) -> ParamRules.Visibility?) -> [Adjust.Listed] {
    Adjust.listed(visible: { control in
      switch visibility(control) {
      case .shown: true
      case .hidden: showHidden
      case .never, nil: false
      }
    }, open: { adjustOpen($0) })
  }
}

/// the Adjust panel's sub-groups, each a disclosure over its controls.
/// each control is a view over its module's own setting: the same
/// FieldState the module's row shows, set the same way. this view reads
/// the panel's layout, not the settings: an edit redraws its own control,
/// and the rows around it only when one shows, hides or changes its units
struct AdjustRows: View {
  let model: EditorModel
  let showHidden: Bool
  /// while the list fills: how many sub-groups show yet. nil: all
  var limit: Int? = nil

  private var state: InspectorState { model.inspector }

  var body: some View {
    let entries = model.adjustLayout.value
    let listed = state.adjust(showHidden: showHidden) { entries[$0]?.visibility }.prefix(limit ?? .max)
    ForEach(listed, id: \.group) { group in
      let open = Binding(get: { group.open }, set: { state.setAdjustOpen(group.group, $0) })
      if group.group == .film, let module = module(entries[.film]?.module) {
        FilmGroup(model: model, module: module, group: group, isExpanded: open, showHidden: showHidden) {
          rows(group, entries, filmOn: module.enabled)
        }
      } else {
        SettingsDisclosure(title: group.group.title, isExpanded: open) {
          rows(group, entries)
        }
      }
    }
  }

  /// the instance by id: ids are constants, so finding it watches no setting
  private func module(_ id: String?) -> ModuleState? {
    id.flatMap { id in model.modules.first { $0.id == id } }
  }

  /// `filmOn`: spektrafilm is on, and its own controls draw the menus
  @ViewBuilder private func rows(_ group: Adjust.Listed, _ entries: [Adjust.Control: AdjustEntry],
                                 filmOn: Bool = false) -> some View {
    switch group.group {
    case .whiteBalance:
      // F5's controls as they are, the module's own: the menu, then
      // temperature and tint
      if let module = module(entries[.whiteBalancePreset]?.module) {
        WhiteBalanceControls(model: model, module: module, showHidden: showHidden, essentials: true)
      } else {
        ForEach(group.controls, id: \.self) { control in
          if case .hidden(let why) = entries[control]?.visibility {
            grayed(Text(control.label).foregroundStyle(.readableTertiary), why)
          }
        }
      }
    default:
      // Film's switch is in its header; with film on, its menus are
      // SpektrafilmControls'. off, they are grayed here with the rest
      let generic = group.controls.filter { $0 != .film && !($0.ownControl && filmOn) }
      ForEach(generic, id: \.self) { control in
        let entry = entries[control]
        let why: String? = if case .hidden(let why) = entry?.visibility { why } else { nil }
        if let entry, let module = module(entry.module), let name = entry.field,
           let field = module.field(named: name) {
          // the control alone watches its value: a view here reading the
          // module's settings was redrawn on each tick of a drag, and with
          // it the whole list (F73)
          let row = FieldControl(field: field, choices: [], label: control.label, display: entry.display,
                                 range: entry.range) { model.set(module, field, value: $0, action: control.undoName) }
          if let why {
            grayed(row.disabled(true), why)
          } else {
            row
          }
        } else if let why {
          grayed(Text(control.label).foregroundStyle(.readableTertiary), why)
        }
      }
    }
  }

  /// a hidden control shown in place, grayed out and saying why, as a
  /// module's hidden setting is (ModuleSection)
  private func grayed(_ content: some View, _ why: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      content
      Text(why)
        .font(.caption)
        .foregroundStyle(.readableSecondary)
    }
  }
}

/// the Film sub-group: spektrafilm's switch in its header, as a module
/// header's (design-adjust.md 1), then the module's own stock and
/// development menus and, with no film data, what to do about it; then
/// the rest of its rows. switched off, the header alone
private struct FilmGroup<Rows: View>: View {
  let model: EditorModel
  let module: ModuleState
  let group: Adjust.Listed
  @Binding var isExpanded: Bool
  let showHidden: Bool
  @ViewBuilder let rows: Rows

  var body: some View {
    let on = module.enabled
    // grayed rows under Show Hidden Settings still disclose
    SettingsDisclosure(title: group.group.title, isExpanded: $isExpanded,
                       expandable: on || group.controls.contains { $0 != .film }) {
      Toggle(Adjust.Control.film.label, isOn: Binding(
        get: { module.enabled },
        set: { model.setEnabled(module, $0, action: Adjust.Control.film.undoName) }))
      .toggleStyle(.checkbox)
      .labelsHidden()
      .tint(.neutralControl)
      .help("Turn film emulation on or off")
    } content: {
      if on { SpektrafilmControls(model: model, module: module, showHidden: showHidden, adjust: true) }
      rows
    }
  }
}
