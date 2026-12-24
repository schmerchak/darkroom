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
    let used = Set(Adjust.Control.allCases.flatMap { control in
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
    let backing = Adjust.backing(of: control, toneMapper: Adjust.toneMapper(in: infos, film: film))
    // Whites and Blacks after film: a position, as AgX's
    if backing?.binding == .filmLevel {
      setFilmLevel(control, value)
      return true
    }
    guard let backing, let name = backing.rowField,
          let module = adjustModule(control, in: infos), let field = module.field(named: name) else { return false }
    // AgX's Whites and Blacks: a position, -1...1, as the slider sets it
    if let end = agxEnd(control, module) {
      set(module, end.setting(value, values: module.values), action: control.undoName, focus: false)
      return true
    }
    // held to the parameter's limits, as a slider or a typed value is
    let held = min(max(value, field.info.min ?? value), field.info.max ?? value)
    if control == .grain {
      set(module, Adjust.grain(held), action: control.undoName, focus: false)
    } else {
      set(module, field, value: held, action: control.undoName, focus: false)
    }
    return true
  }

  /// Whites or Blacks when it is AgX's (Adjust.AgxEnd), from the image's
  /// defaults
  func agxEnd(_ control: Adjust.Control, _ module: ModuleState) -> Adjust.AgxEnd? {
    let side: Adjust.AgxEnd.Side
    switch control {
    case .whites: side = .white
    case .blacks: side = .black
    default: return nil
    }
    let names = Adjust.AgxEnd.fields(side)
    guard module.info.op == Adjust.ToneMapper.agx.op, let end = module.field(named: names.end),
          let power = module.field(named: names.power) else { return nil }
    return Adjust.AgxEnd(side, end: module.startingValue(of: end), power: module.startingValue(of: power))
  }

  /// whether a control's setting is off its default: what its sub-group's
  /// reset would set back (Adjust.owned)
  func adjustModified(_ control: Adjust.Control, toneMapper: Adjust.ToneMapper?, in module: ModuleState) -> Bool {
    switch Adjust.owned(by: control, toneMapper: toneMapper) {
    case .module: !module.atDefaults
    case .fields(let names):
      names.contains { name in module.field(named: name).map { $0.value != module.startingValue(of: $0) } ?? false }
    case .filmLevel: filmLevels[control] != 0
    case .nothing: false
    }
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
  /// the stored value the slider is centered on (Adjust.sliderCenter)
  var center: Double?
  /// an end of the curve after film (FilmLevels), there or not yet
  var filmLevel = false
  let visibility: ParamRules.Visibility
  /// off its default: its sub-group can be reset
  var modified = false
  /// film's: its module is on
  var filmOn = false
}

extension EditorModel {
  /// each control of the panel as things stand. the panel reads it through
  /// adjustLayout, which watches the settings this reads in its place: read
  /// by the panel, every tick of an exposure drag redrew it (F73)
  func adjustEntries() -> [Adjust.Control: AdjustEntry] {
    guard !modules.isEmpty else { return [:] }
    let infos = adjustModules(live: true)
    let mapper = Adjust.toneMapper(in: infos, film: film)
    return Dictionary(uniqueKeysWithValues: Adjust.Control.allCases.map { control in
      let instance = Adjust.module(for: control, in: infos, film: film)
      var entry = AdjustEntry(module: instance?.id, visibility: adjustVisibility(control, in: infos))
      if let instance, let state = modules.first(where: { $0.id == instance.id }) {
        entry.modified = adjustModified(control, toneMapper: mapper, in: state)
        if control == .film { entry.filmOn = state.enabled }
      }
      entry.filmLevel = Adjust.backing(of: control, toneMapper: mapper)?.binding == .filmLevel
      if let instance, let name = Adjust.backing(of: control, toneMapper: mapper)?.rowField,
         let field = instance.fields.first(where: { $0.name == name }) {
        let values = Dictionary(instance.fields.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a })
        entry.field = name
        entry.display = Adjust.display(of: control, field: field, op: instance.op, values: values, toneMapper: mapper)
        entry.center = Adjust.sliderCenter(of: control, field: field, op: instance.op, values: values,
                                           toneMapper: mapper)
        entry.range = ParamRules.sliderRange(of: field, op: instance.op, values: values)
          .map { Adjust.span(of: control, row: $0) }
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

  /// the same, from each control's visibility. a hidden control opened
  /// from the search is listed too, grayed with its reason
  func adjust(showHidden: Bool, _ visibility: (Adjust.Control) -> ParamRules.Visibility?) -> [Adjust.Listed] {
    let revealed = revealedAdjust
    return Adjust.listed(visible: { control in
      switch visibility(control) {
      case .shown: true
      case .hidden: showHidden || control == revealed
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
  /// while the list fills: how many sub-groups show yet, and how many
  /// controls of the last of them. nil: all
  var limit: Int? = nil
  var partial: Int? = nil

  private var state: InspectorState { model.inspector }

  var body: some View {
    let entries = model.adjustLayout.value
    let listed = filling(state.adjust(showHidden: showHidden) { entries[$0]?.visibility })
    // opened from the search: shown even while hidden, and highlighted
    // for a moment, as a module's setting is (ModuleSection)
    let revealed = state.revealedAdjust
    let highlighted = state.highlighted.flatMap { id in
      state.revealed.flatMap { $0.id == id ? Adjust.target(module: $0.module, setting: $0.setting) : nil }
    }
    // keyed as the search's results are, "adjust.light": the list scrolls
    // to a row by its ForEach id
    ForEach(listed, id: \.group.id) { group in
      let open = Binding(get: { group.open }, set: { state.setAdjustOpen(group.group, $0) })
      // a sub-group's reset sets back what its controls shown now own
      let modified = group.controls.contains { entries[$0]?.visibility == .shown && entries[$0]?.modified == true }
      let reset = { model.resetAdjust(group.group) }
      let mark = highlighted?.group == group.group ? highlighted : nil
      let showing = { (control: Adjust.Control) in showHidden || control == revealed }
      // the last sub-group while the list fills: its controls in so far
      let filling = partial != nil && group.group == listed.last?.group ? group.controls.count : nil
      if group.group == .film, let module = module(entries[.film]?.module) {
        let on = entries[.film]?.filmOn == true
        FilmGroup(model: model, module: module, on: on, group: group, isExpanded: open,
                  showHidden: showHidden || revealed?.group == .film, reset: reset, modified: modified,
                  highlighted: mark) {
          rows(group, entries, showing: showing, highlighted: mark?.control,
               filmPickers: on && model.film?.usable == true)
        }
      } else {
        TitledPanel(isExpanded: group.open) {
          DisclosureTitle(title: group.group.title, isExpanded: open, reset: reset, modified: modified,
                          highlighted: mark != nil && mark?.control == nil) {}
        } content: {
          rows(group, entries, showing: showing, highlighted: mark?.control, filling: filling)
        }
      }
    }
  }

  /// the sub-groups in the list yet, the last maybe in part
  private func filling(_ all: [Adjust.Listed]) -> [Adjust.Listed] {
    var listed = Array(all.prefix(limit ?? .max))
    if let partial, let last = listed.popLast() { listed.append(last.prefix(partial)) }
    return listed
  }

  /// the instance by id: ids are constants, so finding it watches no setting
  private func module(_ id: String?) -> ModuleState? {
    id.flatMap { id in model.modules.first { $0.id == id } }
  }

  /// `showing`: a hidden control is shown, grayed with its reason.
  /// `filmPickers`: spektrafilm is on with its data, and its own controls
  /// draw the menus
  @ViewBuilder private func rows(_ group: Adjust.Listed, _ entries: [Adjust.Control: AdjustEntry],
                                 showing: @escaping (Adjust.Control) -> Bool, highlighted: Adjust.Control?,
                                 filling: Int? = nil, filmPickers: Bool = false) -> some View {
    switch group.group {
    case .whiteBalance:
      // F5's controls as they are, the module's own: the menu, then
      // temperature and tint
      if let module = module(entries[.whiteBalancePreset]?.module) {
        WhiteBalanceControls(model: model, module: module,
                             showHidden: group.controls.contains { $0 != .whiteBalancePreset && showing($0) },
                             essentials: true, highlighted: highlighted, rows: filling)
        // what they leave out without saying: a camera whose colors give
        // no temperature. color calibration's lock they say themselves
        ForEach(group.controls.filter { $0 != .whiteBalancePreset }, id: \.self) { control in
          if case .hidden(let why) = entries[control]?.visibility, why != ParamRules.colorCalibrationSetsWhiteBalance {
            grayed(Text(control.label).foregroundStyle(.readableTertiary), why)
              .modifier(SettingHighlight(on: highlighted == control))
          }
        }
      } else {
        ForEach(group.controls, id: \.self) { control in
          if case .hidden(let why) = entries[control]?.visibility {
            grayed(Text(control.label).foregroundStyle(.readableTertiary), why)
              .modifier(SettingHighlight(on: highlighted == control))
          }
        }
      }
    default:
      // Film's switch is in its header; with film on and its data there,
      // its menus are SpektrafilmControls'. otherwise they are grayed here
      // with the rest
      let generic = group.controls.filter { $0 != .film && !($0.ownControl && filmPickers) }
      ForEach(generic.map { (id: "\(group.group.id)/\($0.rawValue)", control: $0) }, id: \.id) { id, control in
        let entry = entries[control]
        let why: String? = if case .hidden(let why) = entry?.visibility { why } else { nil }
        Group {
          if entry?.filmLevel == true, why == nil {
            FilmLevelControl(model: model, control: control)
          } else if let entry, let module = module(entry.module), let end = model.agxEnd(control, module) {
            let row = AgxEndControl(model: model, module: module, control: control, end: end)
            if let why { grayed(row.disabled(true), why) } else { row }
          } else if control == .grain, let entry, let module = module(entry.module),
             let on = module.field(named: "grain_on"), let amount = module.field(named: "grain_amount") {
            let row = GrainControl(model: model, module: module, on: on, amount: amount, entry: entry)
            if let why { grayed(row.disabled(true), why) } else { row }
          } else if let entry, let module = module(entry.module), let name = entry.field,
                    let field = module.field(named: name) {
            // the control alone watches its value: a view here reading the
            // module's settings was redrawn on each tick of a drag, and with
            // it the whole list (F73)
            let row = FieldControl(field: field, choices: [], label: control.label, display: entry.display,
                                   range: entry.range, center: entry.center) {
              model.set(module, field, value: $0, action: control.undoName, focus: false)
            }
            if let why {
              grayed(row.disabled(true), why)
            } else {
              row
            }
          } else if let why {
            grayed(Text(control.label).foregroundStyle(.readableTertiary), why)
          }
        }
        .modifier(SettingHighlight(on: highlighted == control))
        .containerValue(\.settingID, id)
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
    // the row's width, as a control's, for the search's highlight
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Grain as Lightroom's Amount: one slider over spektrafilm's strength
/// that reads 0 while grain is off, and sets the switch along with the
/// strength (Adjust.grain). it reads both settings, so it alone redraws
/// when either changes
private struct GrainControl: View {
  let model: EditorModel
  let module: ModuleState
  let on: FieldState
  let amount: FieldState
  let entry: AdjustEntry

  var body: some View {
    // the strength as Grain shows it, for the slider and the field
    let shown = FieldState(amount.info)
    let _ = shown.value = Adjust.grainAmount(["grain_on": on.value, "grain_amount": amount.value])
    FieldControl(field: shown, choices: [], label: Adjust.Control.grain.label, display: entry.display,
                 range: entry.range) {
      model.set(module, Adjust.grain($0), action: Adjust.Control.grain.undoName, focus: false)
    }
  }
}

/// Whites or Blacks under AgX, as Lightroom's: -100..+100%, moving the
/// range's end and the curve's power there (Adjust.AgxEnd). it reads the
/// settings the position depends on, so it alone redraws when they change
private struct AgxEndControl: View {
  let model: EditorModel
  let module: ModuleState
  let control: Adjust.Control
  let end: Adjust.AgxEnd
  private static let range = SliderRange(everyday: -1...1, limits: -1...1)

  var body: some View {
    let names = ["range_white_relative_ev", "range_black_relative_ev", "curve_pivot_x", end.powerField]
    let values = Dictionary(uniqueKeysWithValues: names.compactMap { name in
      module.field(named: name).map { (name, $0.value) }
    })
    if let field = module.field(named: end.endField) {
      let shown = FieldState(field.info)
      let _ = shown.value = end.position(values)
      FieldControl(field: shown, choices: [], label: control.label,
                   display: FieldDisplay(label: control.label, range: -1...1, defaultValue: 0, scale: 100,
                                         unit: "%", fractionLength: 0),
                   range: Self.range) {
        model.set(module, end.setting($0, values: module.values), action: control.undoName, focus: false)
      }
    }
  }
}

/// Whites or Blacks with film on: -100..+100%, the ends of the curve after
/// it (FilmLevels). it reads that curve and the film and paper, so it alone
/// redraws when they change
private struct FilmLevelControl: View {
  let model: EditorModel
  let control: Adjust.Control
  private static let range = SliderRange(everyday: -1...1, limits: -1...1)

  var body: some View {
    // any number of the module's: the display says all that shows
    if let field = model.modules.first(where: { $0.info.op == FilmLevels.op })?.arrays.first {
      let shown = FieldState(field.info)
      let _ = shown.value = model.filmLevels[control]
      FieldControl(field: shown, choices: [], label: control.label,
                   display: FieldDisplay(label: control.label, range: -1...1, defaultValue: 0, scale: 100,
                                         unit: "%", fractionLength: 0),
                   range: Self.range) {
        model.setFilmLevel(control, $0)
      }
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
  let on: Bool
  let group: Adjust.Listed
  @Binding var isExpanded: Bool
  let showHidden: Bool
  let reset: () -> Void
  let modified: Bool
  /// opened from the search a moment ago: the sub-group, or one of its controls
  let highlighted: Adjust.Target?
  @ViewBuilder let rows: Rows

  var body: some View {
    // grayed rows under Show Hidden Settings still disclose
    let expandable = on || group.controls.contains { $0 != .film }
    TitledPanel(isExpanded: expandable && isExpanded) {
      DisclosureTitle(title: group.group.title, isExpanded: $isExpanded, expandable: expandable, reset: reset,
                      modified: modified, highlighted: highlighted != nil && highlighted?.control == nil) {
        Toggle(Adjust.Control.film.label, isOn: Binding(
          get: { module.enabled },
          set: { model.setEnabled(module, $0, action: Adjust.Control.film.undoName) }))
        .toggleStyle(.checkbox)
        .labelsHidden()
        .tint(.neutralControl)
        .help("Turn film emulation on or off")
      }
    } content: {
      if on {
        SpektrafilmControls(model: model, module: module, showHidden: showHidden, adjust: true,
                            highlighted: highlighted?.control)
      }
      rows
    }
  }
}
