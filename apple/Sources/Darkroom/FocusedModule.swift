import DarktableKit
import SwiftUI

extension EditorModel {
  /// the focused module, as the Module menu has it: nil once it has left
  /// the list
  var focusedModule: ModuleState? {
    guard let id = focus.id, let module = modules.first(where: { $0.id == id }),
          inspector.lists(module, in: self) else { return nil }
    return module
  }

  /// what a module header's disclosure does: opens or closes the module,
  /// with `all` every one `listed`, and moves the focus with it
  func disclose(_ module: ModuleState, open: Bool, all: Bool, listed: [String]) {
    withAnimation(.easeInOut(duration: 0.2)) { setOpen(module, open, all: all, listed: listed) }
  }

  /// what a module header's switch does: on opens the module and off
  /// closes it, as its disclosure does (darktable's activate_expand,
  /// imageop.c:1326-1356). only the switch: undo, Reset All, Adjust and a
  /// module replaced by another leave the open modules as they are
  func switchFromHeader(_ module: ModuleState, on: Bool) {
    // one animation around both: starting it after the edit lays the
    // inspector out twice, 28 ms more on the main thread
    withAnimation(.easeInOut(duration: 0.2)) {
      setEnabled(module, on)
      if module.enabled == on { setOpen(module, on) }
    }
  }

  private func setOpen(_ module: ModuleState, _ open: Bool, all: Bool = false, listed: [String] = []) {
    inspector.expanded = ModuleHeader.expanded(inspector.expanded, setting: module.id, open: open, listed: listed,
                                               all: all)
    focus.disclosed(module.id, open: open, all: all)
  }

  /// a module opened other than by its header: a new instance, or one the
  /// search found
  func openModule(_ id: String) {
    inspector.expanded.insert(id)
    focus.disclosed(id, open: true)
  }

  /// one of the module's own controls was used. not in crop mode: its pane
  /// sets crop's settings too
  func focusEdited(_ module: ModuleState) {
    guard !cropping, focus.id != module.id else { return }
    focus.edited(module.id, expanded: inspector.expanded)
  }

  /// each module's own flag, which its header reads
  func markFocused() {
    for module in modules where module.focused != (module.id == focus.id) { module.focused.toggle() }
  }
}

extension InspectorState {
  /// whether the list shows the module: its group is open, it is not
  /// hidden, and it has something to show
  func lists(_ module: ModuleState, in model: EditorModel) -> Bool {
    let info = module.info
    let item = ModuleGroups.Item(id: module.id, op: info.op, enabled: module.enabled, canDisable: info.canDisable,
                                 hidden: hiddenOps.contains(info.op), pinned: pinned.contains(module.id),
                                 settingsShow: Self.hasSettings(info, model, showHidden: false), retired: info.deprecated)
    guard item.isOffered(showHiddenSettings: UserDefaults.standard.bool(forKey: HiddenSettings.key)) else { return false }
    let showHiddenModules = UserDefaults.standard.bool(forKey: HiddenModules.showKey)
    let group = ModuleGroups.partition([item], favorites: favorites, showHiddenModules: showHiddenModules)
      .group(of: module.id)
    switch group {
    case nil: return false
    case .pipeline:
      return pipelineOpen(modified: model.modules.contains {
        !$0.info.canDisable && $0.enabled && !favorites.contains($0.info.op) && !$0.layout(in: model).atDefaults
      })
    case let group?: return sectionOpen(group)
    }
  }
}

/// the keyboard focus on a header's switch, reset or chevron grants its
/// module the focus. a modifier of its own, as FocusedTint, so that a focus
/// change redraws neither the header nor the module's rows
struct FocusedHeader: ViewModifier {
  let model: EditorModel
  let module: ModuleState
  @FocusState private var keyboard: Bool

  func body(content: Content) -> some View {
    content
      .focused($keyboard)
      .onChange(of: keyboard) { model.focus.keyboard(module.id, keyboard) }
  }
}

/// the focused module's header tinted
struct FocusedTint: ViewModifier {
  let module: ModuleState
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    content
      .background {
        if module.focused {
          RoundedRectangle(cornerRadius: ButtonHighlight.cornerRadius)
            .fill((colorScheme == .dark ? Color.white : .black)
              .opacity(ModuleHeader.focusedAlpha(dark: colorScheme == .dark)))
            // to the outer edge of the chevron's slot, and as far on the
            // other side
            .padding(.horizontal, -ModuleHeader.trailingOverhang)
        }
      }
  }
}

/// VoiceOver reads the focused module's name as selected
struct FocusedTrait: ViewModifier {
  let module: ModuleState

  func body(content: Content) -> some View {
    content.accessibilityAddTraits(module.focused ? .isSelected : [])
  }
}

/// drops the focus when its module leaves the list: its group closes, or
/// it is hidden, deleted or undone away
struct FocusFollowsList: ViewModifier {
  let model: EditorModel
  @AppStorage(HiddenModules.showKey) private var showHiddenModules = false

  func body(content: Content) -> some View {
    let _ = showHiddenModules
    content.onChange(of: model.focus.id != nil && !model.modules.isEmpty && model.focusedModule == nil) { _, gone in
      if gone { model.focus.drop() }
    }
  }
}
