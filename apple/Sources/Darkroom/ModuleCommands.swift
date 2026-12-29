import DarktableKit
import SwiftUI

extension EditorModel {
  /// opens the sheet that renames an instance
  func askForName(of module: ModuleState) {
    newName = module.label.named ? module.label.suffix ?? "" : ""
    renaming = module
  }

  func subject(_ module: ModuleState) -> ModuleCommand.Subject {
    let op = module.info.op
    return .init(title: module.title, module: DisplayText.title(module.info.name),
                 canMultiInstance: module.info.canMultiInstance, canMoveUp: module.info.canMoveLater,
                 canMoveDown: module.info.canMoveEarlier, instances: module.instances,
                 atDefaults: module.layout(in: self).atDefaults, favorite: inspector.favorites.contains(op),
                 hidden: inspector.hiddenOps.contains(op), busy: changingInstances || renaming != nil,
                 covered: chrome.shownMode != .modules || chrome.allHidden)
  }

  func perform(_ command: ModuleCommand, on module: ModuleState) {
    let op = module.info.op
    switch command {
    case .newInstance: newInstance(of: module, duplicate: false)
    case .duplicate: newInstance(of: module, duplicate: true)
    case .rename: askForName(of: module)
    case .moveUp: moveInstance(module, up: true)
    case .moveDown: moveInstance(module, up: false)
    case .reset: reset(module)
    case .delete: deleteInstance(module)
    // every instance of the module: both lists are kept by op. adding a
    // hidden module shows it again; hiding a favorite removes it
    case .favorite: inspector.setFavorite(op, !inspector.favorites.contains(op))
    case .hide: inspector.setHidden(op, !inspector.hiddenOps.contains(op))
    }
  }
}

/// a module's commands (ModuleCommand), in its header's context menu and
/// in the menu bar
struct ModuleCommandItems: View {
  let model: EditorModel
  /// nil: no module has the focus
  let module: ModuleState?
  let menu: ModuleCommand.Menu

  var body: some View {
    let subject = module.map(model.subject), groups = ModuleCommand.groups(for: subject, in: menu)
    ForEach(groups, id: \.self) { group in
      if group != groups.first { Divider() }
      ForEach(group, id: \.self) { command in
        Button(command.title(subject, in: menu)) {
          if let module { model.perform(command, on: module) }
        }
        .keyboardShortcut(command == .duplicate && menu == .menuBar ? .duplicateModule : nil)
        .disabled(!command.isEnabled(subject))
      }
    }
  }
}

/// the same in VoiceOver's actions, named as in the header's context menu. a view
/// of its own: a change of what applies updates no header
struct ModuleCommandActions: View {
  let model: EditorModel
  let module: ModuleState

  var body: some View {
    let subject = model.subject(module)
    ForEach(ModuleCommand.groups(for: subject, in: .context).flatMap { $0 }, id: \.self) { command in
      Button(command.title(subject, in: .context)) { model.perform(command, on: module) }
    }
  }
}

/// the Module menu, after Image: a module header's context menu for the
/// focused module, as the HIG has every context menu command in the menu
/// bar too
struct ModuleCommands: Commands {
  let model: EditorModel

  var body: some Commands {
    CommandMenu("Module") { FocusedModuleItems(model: model) }
  }
}

/// a view of its own, so that a focus change updates this menu and not
/// every command
private struct FocusedModuleItems: View {
  let model: EditorModel
  // read for its changes: a hidden module leaves the list with it
  @AppStorage(HiddenModules.showKey) private var showHiddenModules = false

  var body: some View {
    let _ = showHiddenModules
    ModuleCommandItems(model: model, module: model.focusedModule, menu: .menuBar)
  }
}

/// the sheet that renames an instance. on the window, not the inspector,
/// which may slide out under it. a sheet, not an alert: an alert's text field did not take the focus
struct RenameSheetHost: ViewModifier {
  @Bindable var model: EditorModel

  func body(content: Content) -> some View {
    content.sheet(item: $model.renaming) { module in
      RenameSheet(title: module.title, name: $model.newName) { model.renameInstance(module, to: model.newName) }
    }
  }
}
