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
          ProgressView(value: Double(progress.done), total: Double(progress.total)) {
            Text(progress.summary).monospacedDigit()
          }
          .frame(width: 240)
          // undone half way it could not be told what is where
          if !progress.isBack {
            StopButton(title: "Stop", help: progress.kind == .trash ? "Stop. Photos already in the Trash stay there."
                         : "Stop. Photos already removed stay removed.") { removing.stop() }
          }
        }
      } else if let trouble = removing.trouble {
        CornerNote {
          Text(trouble.summary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
          if trouble.total > 1 { FailuresButton(failures: trouble.failures) }
          if trouble.canGoOn {
            Button("Remove Anyway") { removing.removeAnyway() }
              .help("Remove from the library, with edits saved nowhere else. You can undo this until you quit.")
          }
          CloseButton { removing.dismissTrouble() }
        }
      }
    }
    .animation(.default, value: removing.progress == nil)
    .animation(.default, value: removing.trouble)
  }
}

extension AppDelegate {
  /// Command-Delete from wherever the focus is, but text, and Delete alone,
  /// which is for an album's photos and does nothing elsewhere. true: that is
  /// all it does
  static func takesDelete(_ event: NSEvent, _ model: EditorModel) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift]), focus = event.window?.firstResponder
    guard event.keyCode == 51 || event.keyCode == 117 else { return false }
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
    let current = selection.current, places = library.list
    return selection.photos.sorted {
      if ($0 == current) != ($1 == current) { return $0 == current }
      return (places.place(of: $0) ?? .max, $0) < (places.place(of: $1) ?? .max, $1)
    }
  }

  func remove(_ kind: PhotoRemoving.Kind) {
    guard canRemove, window?.attachedSheet == nil else { return }
    // typed for the photo: a step of its own, before this one
    endTyping()
    let photos = kind == .library ? selectedPhotos.filter(LibraryPhoto.isInLibrary) : selectedPhotos
    guard !photos.isEmpty else { return }
    // to the Trash by way of the library, which can bring all of it back
    admission(photos) { [weak self] photos in
      guard let self else { return }
      removing.remove(photos, kind, names: Dictionary(uniqueKeysWithValues: photos.map { ($0, self.name(of: $0)) }))
    }
  }
}
