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

  /// the ops the panel's controls set, and those their rules consult
  private static let adjustReads: Set<String> = {
    let used = Set(Adjust.inPanel.compactMap { Adjust.backing(of: $0, toneMapper: nil)?.op })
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

  /// a slider of the panel set to a value of its parameter: as the
  /// module's own row sets it, the step named for the control. false if
  /// the control is no plain number, or its module is missing
  @discardableResult
  func setAdjust(_ control: Adjust.Control, value: Double) -> Bool {
    let infos = adjustModules(live: true)
    guard let backing = Adjust.backing(of: control, toneMapper: Adjust.toneMapper(in: infos, film: film)),
          case .number(let name, _, _) = backing.binding,
          let module = adjustModule(control, in: infos), let field = module.field(named: name) else { return false }
    set(module, field, value: value, action: control.undoName)
    return true
  }
}

extension InspectorState {
  /// the panel's sub-groups as listed, with the controls each shows, or
  /// grays out with Show Hidden Settings. `live`: see adjustModules
  func adjust(_ model: EditorModel, showHidden: Bool, live: Bool) -> [Adjust.Listed] {
    guard !model.modules.isEmpty else { return [] }
    let modules = model.adjustModules(live: live)
    return Adjust.listed(visible: { control in
      switch model.adjustVisibility(control, in: modules) {
      case .shown: true
      case .hidden: showHidden
      case .never: false
      }
    }, open: { adjustOpen($0) })
  }
}

/// the Adjust panel's sub-groups, each a disclosure over its controls.
/// each control is a view over its module's own setting: the same
/// FieldState the module's row shows, set the same way
struct AdjustRows: View {
  let model: EditorModel
  let showHidden: Bool
  /// while the list fills: how many sub-groups show yet. nil: all
  var limit: Int? = nil

  private var state: InspectorState { model.inspector }

  var body: some View {
    // live: a control hidden by another setting (exposure's mode) goes
    // as that setting changes
    let modules = model.adjustModules(live: true)
    let listed = state.adjust(model, showHidden: showHidden, live: true).prefix(limit ?? .max)
    ForEach(listed, id: \.group) { group in
      SettingsDisclosure(title: group.group.title,
                         isExpanded: Binding(get: { group.open }, set: { state.setAdjustOpen(group.group, $0) })) {
        rows(group, modules)
      }
    }
  }

  @ViewBuilder private func rows(_ group: Adjust.Listed, _ modules: [ModuleInfo]) -> some View {
    switch group.group {
    case .whiteBalance:
      // F5's controls as they are, the module's own: the menu, then
      // temperature and tint
      if let module = model.adjustModule(.whiteBalancePreset, in: modules) {
        WhiteBalanceControls(model: model, module: module, showHidden: showHidden, essentials: true)
      } else {
        missing(group, modules)
      }
    default:
      ForEach(group.controls, id: \.self) { control in
        number(control, modules)
      }
    }
  }

  /// a control whose module is missing, under Show Hidden Settings
  @ViewBuilder private func missing(_ group: Adjust.Listed, _ modules: [ModuleInfo]) -> some View {
    ForEach(group.controls, id: \.self) { control in
      if case .hidden(let why) = model.adjustVisibility(control, in: modules) {
        grayed(Text(control.label).foregroundStyle(.readableTertiary), why)
      }
    }
  }

  @ViewBuilder private func number(_ control: Adjust.Control, _ modules: [ModuleInfo]) -> some View {
    if let module = model.adjustModule(control, in: modules),
       let backing = Adjust.backing(of: control, toneMapper: Adjust.toneMapper(in: modules, film: model.film)),
       case .number(let name, _, _) = backing.binding, let field = module.field(named: name) {
      // shown as the module's row shows it: its units, span and limits
      let values = module.values
      let row = FieldControl(
        field: field, choices: [], label: control.label,
        display: ParamRules.display(of: field.info, op: module.info.op, values: values),
        range: ParamRules.sliderRange(of: field.info, op: module.info.op, values: values)
      ) { model.set(module, field, value: $0, action: control.undoName) }
      if case .hidden(let why) = model.adjustVisibility(control, in: modules) {
        grayed(row.disabled(true), why)
      } else {
        row
      }
    } else if case .hidden(let why) = model.adjustVisibility(control, in: modules) {
      grayed(Text(control.label).foregroundStyle(.readableTertiary), why)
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
