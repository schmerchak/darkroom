import DarktableKit
import SwiftUI

/// in the Edit menu, for what is selected. a view of its own: a copy updates no
/// other command
struct SettingsCommandItems: View {
  let model: EditorModel

  var body: some View {
    Button(Shortcut.copySettings.name) { model.copySettings() }
      .keyboardShortcut(.copySettings)
      .disabled(!model.canCopySettings)
    Button(Shortcut.pasteSettings.name) { model.pasteSettings() }
      .keyboardShortcut(.pasteSettings)
      .disabled(!model.canPasteSettings)
    // the bar has it only where there is room
    Menu("Settings to Copy") { SettingsGroupItems(pasting: model.pasting) }
  }
}

struct SettingsGroupItems: View {
  @Bindable var pasting: SettingsPasting

  var body: some View {
    ForEach(SettingsGroups.each, id: \.group) { group, title in
      Toggle(title, isOn: Binding(get: { pasting.groups.contains(group) }, set: { on in
        if on { pasting.groups.insert(group) } else { pasting.groups.remove(group) }
      }))
    }
  }
}

/// in the bottom bar
struct CopySettingsControls: View {
  let model: EditorModel

  var body: some View {
    HStack(spacing: 0) {
      Button { model.copySettings() } label: { Image(systemName: "document.on.document") }
        .buttonStyle(SlotButtonStyle())
        .disabled(model.pasting.groups.isEmpty)
        .help("Copy Edit Settings", .copySettings)
        .accessibilityLabel("Copy Edit Settings")
      Menu { SettingsGroupItems(pasting: model.pasting) } label: { Image(systemName: "gearshape") }
        .menuStyle(.button)
        .buttonStyle(SlotButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Settings to Copy")
        .accessibilityLabel("Settings to Copy")
    }
  }
}

/// a paste into many photos, and what did not go as asked, as RemovingNote
struct PastingNote: View {
  let pasting: SettingsPasting

  var body: some View {
    Group {
      if let progress = pasting.progress {
        CornerNote {
          NoteProgress(progress.summary, done: progress.done, total: progress.total)
          if !progress.isBack {
            StopButton(title: "Stop", help: "Stop. Photos already pasted into keep the settings.") { pasting.stop() }
          }
        }
      } else if let trouble = pasting.trouble {
        CornerNote {
          NoteText(trouble.summary)
          if trouble.failures.count > 1 { FailuresButton(failures: trouble.failures) }
          CloseButton { pasting.dismissTrouble() }
        }
      }
    }
    .motion(value: pasting.progress == nil)
    .motion(value: pasting.trouble)
  }
}

extension EditorModel {
  /// not in crop mode, whose box is not the photo's yet
  private var hasSettings: Bool { gridShown ? hasSelection : photo != nil && !cropping }
  var canCopySettings: Bool { hasSettings && !pasting.groups.isEmpty && !(gridShown && currentIsOutside) }
  var canPasteSettings: Bool { hasSettings && pasting.hasCopy }

  /// `only` as in `targets`
  func copySettings(_ only: Int? = nil) {
    guard only.map(isTarget) ?? canCopySettings, window?.attachedSheet == nil, let photo = only ?? (gridShown ? selection.current : photo) else { return }
    endTyping()
    pasting.copy(photo, openEdit(photo)?.session)
  }

  func pasteSettings(_ only: Int? = nil) {
    guard only.map(isTarget) ?? canPasteSettings, window?.attachedSheet == nil else { return }
    // a step of its own, before this one
    endTyping()
    admission(targets(only)) { [weak self] photos in
      guard let self else { return }
      pasting.paste(into: photos, names: names(of: photos))
    }
  }
}
