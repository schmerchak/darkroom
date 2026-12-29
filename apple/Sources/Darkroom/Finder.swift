import AppKit
import DarktableKit
import SwiftUI

/// in the File menu, for what is selected. a view of its own, as DeselectItem
struct ShowInFinderItem: View {
  let model: EditorModel

  var body: some View {
    Button(FinderFiles.title) { model.showInFinder() }
      .disabled(!model.canShowInFinder)
  }
}

/// in the context menu of a folder in the sidebar
struct ShowFolderInFinderItem: View {
  let model: EditorModel
  let path: String

  var body: some View {
    Button(FinderFiles.title) { model.showInFinder(folder: path) }
  }
}

extension FinderFiles {
  static let title = "Show in Finder"
}

extension EditorModel {
  var canShowInFinder: Bool { (gridShown ? hasSelection : photo != nil) && finder.isThere }

  /// `only` as in `targets`
  func showInFinder(_ only: Int? = nil) {
    let photos = targets(only)
    guard let first = photos.first, window?.attachedSheet == nil else { return }
    Task {
      guard let trouble = await finder.show(photos) else { return }
      finder.ask(selection)
      cannotShow(photos.count > 1 ? nil : name(of: first), trouble)
    }
  }

  func showInFinder(folder: String) {
    Task {
      if let trouble = await finder.show(folder: folder) { cannotShow((folder as NSString).lastPathComponent, trouble) }
    }
  }

  func showInFinder(files: [String]) {
    Task {
      if let trouble = await finder.show(files: files) { cannotShow(files.count > 1 ? nil : (files[0] as NSString).lastPathComponent, trouble) }
    }
  }

  /// nil: several photos
  private func cannotShow(_ name: String?, _ trouble: FileState) {
    let what = name.map { "“\($0)”" } ?? "The photos"
    let why = switch trouble {
    case .offline: name == nil ? "Their disk isn’t connected." : "Its disk isn’t connected."
    default: name == nil ? "The files were moved, renamed or deleted." : "It was moved, renamed or deleted."
    }
    fail("\(what) can’t be shown in the Finder.", why)
  }
}
