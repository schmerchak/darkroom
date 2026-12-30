import AppKit
import DarktableKit
import SwiftUI

/// in the Image menu, for what is selected
struct RemoveCommandItems: View {
  let model: EditorModel

  var body: some View {
    let count = model.severalSelected ?? 1
    Group {
      Button(PhotoRemoving.Kind.trash.title(count)) { model.remove(.trash) }
        .keyboardShortcut(.trash)
      Button(PhotoRemoving.Kind.library.title(count)) { model.remove(.library) }
    }
    .disabled(!model.canRemove)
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
  /// which is for an album's photos, and elsewhere for those whose files are
  /// gone. true: that is all it does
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
    if !event.isARepeat {
      if model.shownAlbum != nil { model.removeFromAlbum() } else { model.removeMissing() }
    }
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
    let photos = targets(only)
    removing.remove(photos, kind, names: names(of: photos))
  }

  /// those of the selected whose files were deleted leave the library. the disk
  /// is asked: a thumbnail may be from before that
  func removeMissing() {
    guard canRemove, window?.attachedSheet == nil else { return }
    let photos = targets(nil)
    Task {
      let missing = await Task.detached { photos.filter { PhotoLibrary.state(of: $0) == .missing } }.value
      guard !missing.isEmpty else { return }
      endTyping()
      removing.remove(missing, .library, names: names(of: missing))
    }
  }
}
