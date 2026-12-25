import DarktableKit
import SwiftUI

/// in the Edit menu, for what is selected. a view of its own: a copy updates no
/// other command
struct SettingsCommandItems: View {
  let model: EditorModel

  var body: some View {
    Button("Copy Edit Settings") { model.copySettings() }
      .keyboardShortcut(.copySettings)
      .disabled(!model.canCopySettings)
    Button("Paste Edit Settings") { model.pasteSettings() }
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
          ProgressView(value: Double(progress.done), total: Double(progress.total)) {
            Text(progress.summary).monospacedDigit()
          }
          .frame(width: 240)
          if !progress.isBack {
            StopButton(title: "Stop", help: "Stop. Photos already pasted into keep the settings.") { pasting.stop() }
          }
        }
      } else if let trouble = pasting.trouble {
        CornerNote {
          Text(trouble.summary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
          if trouble.failures.count > 1 { FailuresButton(failures: trouble.failures) }
          CloseButton { pasting.dismissTrouble() }
        }
      }
    }
    .animation(.default, value: pasting.progress == nil)
    .animation(.default, value: pasting.trouble)
  }
}

extension EditorModel {
  /// not in crop mode, whose box is not the photo's yet
  private var hasSettings: Bool { gridShown ? hasSelection : photo != nil && !cropping }
  var canCopySettings: Bool { hasSettings && !pasting.groups.isEmpty && !(gridShown && currentIsOutside) }
  var canPasteSettings: Bool { hasSettings && pasting.hasCopy }

  func copySettings() {
    guard canCopySettings, window?.attachedSheet == nil, let photo = gridShown ? selection.current : photo else { return }
    endTyping()
    pasting.copy(photo, openEdit(photo)?.session)
  }

  func pasteSettings() {
    guard canPasteSettings, window?.attachedSheet == nil else { return }
    // a step of its own, before this one
    endTyping()
    let current = selection.current, places = library.list
    let photos = selection.photos.sorted {
      if ($0 == current) != ($1 == current) { return $0 == current }
      return (places.place(of: $0) ?? .max, $0) < (places.place(of: $1) ?? .max, $1)
    }
    admission(photos) { [weak self] photos in
      guard let self else { return }
      pasting.paste(into: photos, names: Dictionary(uniqueKeysWithValues: photos.map { ($0, self.name(of: $0)) }))
    }
  }
}
