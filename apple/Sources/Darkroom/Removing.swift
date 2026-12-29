import AppKit
import DarktableKit
import SwiftUI

/// in the Image menu, for what is selected
struct RemoveCommandItems: View {
  let model: EditorModel

  var body: some View {
    let count = model.severalSelected ?? 1, inLibrary = count - model.outsideSelected
    Group {
      Button(PhotoRemoving.Kind.trash.title(count)) { model.remove(.trash) }
        .keyboardShortcut(.trash)
      Button(PhotoRemoving.Kind.library.title(max(inLibrary, 1))) { model.remove(.library) }
        .disabled(inLibrary < 1)
    }
    .disabled(!model.canRemove)
  }
}

/// photos on their way out of the library or back, if that takes a while, and
/// those that stayed, over the canvas's corner as what is added is
struct RemovingNote: View {
  let removing: PhotoRemoving

  var body: some View {
    Group {
      if let progress = removing.progress {
        CornerNote {
          NoteProgress(progress.summary, done: progress.done, total: progress.total)
          // undone half way it could not be told what is where
          if !progress.isBack {
            StopButton(title: "Stop", help: progress.kind == .trash ? "Stop. Photos already in the Trash stay there."
                         : "Stop. Photos already removed stay removed.") { removing.stop() }
          }
        }
      } else if let trouble = removing.trouble {
        CornerNote {
          NoteText(trouble.summary)
          if trouble.total > 1 { FailuresButton(failures: trouble.failures) }
          if trouble.canGoOn {
            Button("Remove Anyway") { removing.removeAnyway() }
              .help("Remove from the library, with edits saved nowhere else. You can undo this until you quit.")
          }
          CloseButton { removing.dismissTrouble() }
        }
      }
    }
    .motion(value: removing.progress == nil)
    .motion(value: removing.trouble)
  }
}

extension NSEvent {
  /// of the keys that go with another. not Caps Lock, or what an arrow key has by itself
  var heldKeys: ModifierFlags { modifierFlags.intersection([.command, .control, .option, .shift]) }
}

extension AppDelegate {
  /// Delete and Forward Delete
  static let deleteKeys: Set<UInt16> = [51, 117]

  /// Command-Delete from wherever the focus is, but text, and Delete alone,
  /// which is for an album's photos and does nothing elsewhere. true: that is
  /// all it does
  static func takesDelete(_ event: NSEvent, _ model: EditorModel) -> Bool {
    let flags = event.heldKeys, focus = event.window?.firstResponder
    guard deleteKeys.contains(event.keyCode) else { return false }
    if flags == .command, event.keyCode == 51 {
      // the menu item's key would come before the text
      if let text = focus as? NSText {
        text.keyDown(with: event)
      } else if event.window === model.window, !event.isARepeat {
        // held down it would take one photo after another
        model.remove(.trash)
      }
      return true
    }
    // a curve removes its point with it
    guard flags.isEmpty, event.window === model.window, !(focus is NSText), !usesArrows(focus) else { return false }
    if !event.isARepeat { model.removeFromAlbum() }
    return true
  }
}

extension EditorModel {
  /// not in crop mode, whose keys are the crop's, nor behind a sheet
  var canRemove: Bool { gridShown ? hasSelection : photo != nil && !cropping }

  /// the current one first, and the others as they are listed
  var selectedPhotos: [Int] {
    let listed = library.list.inOrder(selection.photos), current = selection.current
    return listed.filter { $0 == current } + listed.filter { $0 != current }
  }

  /// `only` as in `targets`
  func remove(_ kind: PhotoRemoving.Kind, _ only: Int? = nil) {
    guard only.map(isTarget) ?? canRemove, window?.attachedSheet == nil else { return }
    // typed for the photo: a step of its own, before this one
    endTyping()
    let photos = kind == .library ? targets(only).filter(LibraryPhoto.isInLibrary) : targets(only)
    guard !photos.isEmpty else { return }
    // to the Trash by way of the library, which can bring all of it back
    admission(photos) { [weak self] photos in
      guard let self else { return }
      removing.remove(photos, kind, names: names(of: photos))
    }
  }
}
