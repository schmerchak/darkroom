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
                 hidden: inspector.hiddenOps.contains(op), busy: changingInstances || renaming != nil, covered: cropping)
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

/// a module's commands (ModuleCommand), in its header's context menu
struct ModuleCommandItems: View {
  let model: EditorModel
  let module: ModuleState?
  let menu: ModuleCommand.Menu

  var body: some View {
    let subject = module.map(model.subject)
    ForEach(ModuleCommand.groups, id: \.self) { group in
      if group != ModuleCommand.groups.first { Divider() }
      ForEach(group, id: \.self) { command in
        Button(command.title(subject, in: menu)) {
          if let module { model.perform(command, on: module) }
        }
        .disabled(!command.isEnabled(subject))
      }
    }
  }
}

/// the sheet that renames an instance. a sheet, not an alert: an alert's
/// text field did not take the focus
struct RenameSheetHost: ViewModifier {
  @Bindable var model: EditorModel

  func body(content: Content) -> some View {
    content.sheet(item: $model.renaming) { module in
      RenameSheet(title: module.title, name: $model.newName) { model.renameInstance(module, to: model.newName) }
    }
  }
}
