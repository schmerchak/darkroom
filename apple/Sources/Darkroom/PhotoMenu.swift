import AppKit
import DarktableKit
import SwiftUI

/// tells that a photo's context menu opened, and closed
final class PhotoMenuWatch: NSObject, NSMenuDelegate {
  private let mark: (Bool) -> Void
  init(_ mark: @escaping (Bool) -> Void) { self.mark = mark }
  func menuWillOpen(_ menu: NSMenu) { mark(true) }
  func menuDidClose(_ menu: NSMenu) { mark(false) }
}

/// a photo's context menu. the menu bar's items have the same titles and do the
/// same
struct PhotoMenuItems: View {
  let model: EditorModel
  let only: Int?

  var body: some View {
    let groups = PhotoCommand.groups(for: model.subject(only))
    ForEach(groups, id: \.self) { group in
      if group != groups.first { Divider() }
      ForEach(group, id: \.self) { item($0) }
    }
  }

  @ViewBuilder private func item(_ command: PhotoCommand) -> some View {
    let count = only == nil ? model.severalSelected ?? 1 : 1
    switch command {
    case .pick: flag(.pick)
    case .reject: flag(.reject)
    case .unflag: flag(.none)
    case .rating: Menu("Rating") { RatingItems(model: model, only: only, hasKeys: false) }
    case .label: Menu("Color Label") { LabelItems(label: model.marks(of: only).label) { label in model.mark(only) { $0.set(label, only: only) } } }
    case .addToAlbum: Menu("Add to Album") { AddToAlbumItems(model: model, only: only) }
    case .removeFromAlbum: Button(PhotoAlbums.removeTitle(count)) { model.removeFromAlbum(only) }
    case .copySettings: Button(Shortcut.copySettings.name) { model.copySettings(only) }
    case .pasteSettings: Button(Shortcut.pasteSettings.name) { model.pasteSettings(only) }
    case .export: Button(ExportModel.title(count)) { model.export(only) }
    case .showInFinder: Button(FinderFiles.title) { model.showInFinder(only) }
    case .locate: Button(PhotoLocating.title) { model.locate(only) }
    case .trash: Button(PhotoRemoving.Kind.trash.title(count)) { model.remove(.trash, only) }
    }
  }

  private func flag(_ flag: PhotoFlag) -> some View { Button(flag.title) { model.flag(flag, only) } }
}

extension EditorModel {
  /// whom a command is for: the photo a context menu was opened on, if that is
  /// not selected, and with nil those that are, the current one first
  func targets(_ only: Int?) -> [Int] { only.map { [$0] } ?? selectedPhotos }

  /// that photo can be given something: it may have left the list with its menu
  /// open
  func isTarget(_ only: Int) -> Bool { (gridShown || !cropping) && listed(only) != nil }

  /// the photo's own, and with nil what the bar and the menu bar show
  func marks(of only: Int?) -> PhotoMarks { only.flatMap(listed)?.marks ?? marks.marks }

  /// a photo's context menu: on a selected one it is for all that are, as in the
  /// Finder, and on another for that one, which is marked while the menu is
  /// open: the selection stays as it is. nil: none now. `photo`: nil on the
  /// canvas, whose photo is a selected one
  func menu(of photo: Int?, mark: @escaping (Bool) -> Void = { _ in }) -> NSMenu? {
    guard picking == nil, gridShown || !cropping, window?.attachedSheet == nil else { return nil }
    let only = photo.flatMap { selection.photos.contains($0) ? nil : $0 }
    guard only.map(isTarget) ?? !selection.isEmpty else { return nil }
    let menu = NSHostingMenu(rootView: PhotoMenuItems(model: self, only: only))
    menu.allowsContextMenuPlugIns = false
    if only != nil {
      // the menu does not keep it
      menuWatch = PhotoMenuWatch(mark)
      menu.delegate = menuWatch
    }
    return menu
  }

  func subject(_ only: Int?) -> PhotoCommand.Subject {
    let photos = only.map { [$0] } ?? selection.photos
    // the one in the window may not be listed
    let flags = photos.map { ($0 == marks.image ? marks.marks : listed($0)?.marks ?? PhotoMarks()).flag }
    return .init(flags: Set(flags), inAlbum: shownAlbum != nil,
                 canCopySettings: only.map { _ in !pasting.groups.isEmpty } ?? canCopySettings,
                 canPasteSettings: only.map { _ in pasting.hasCopy } ?? canPasteSettings,
                 canExport: only.map { _ in !export.running && !export.showingSheet } ?? canExport,
                 // the menu does not wait for the disk: what its thumbnail found
                 hasFile: only.map { [.missing, .offline].contains(thumbnails.thumbnail(of: $0, pixels: 1)?.state) != true } ?? finder.isThere,
                 isOne: photos.count == 1)
  }

  func export(_ only: Int? = nil) { export.present(only.map { [$0] }) }
}
