import DarktableKit
import SwiftUI

/// the library in the window's sidebar: its lists, then its folders. the
/// system's own sidebar and list, so its rows, selection and material are
/// too
struct Sidebar: View {
  let model: EditorModel

  var body: some View {
    let library = model.library
    List(selection: Binding(get: { library.isLoaded ? library.selection : nil }, set: { if let source = $0 { model.choose(source) } })) {
      Section(isExpanded: isOpen(.library)) {
        ForEach(library.libraryRows, id: \.self) { source in
          Label(source.title, systemImage: source.symbol).badge(library.counts[source] ?? 0)
        }
      } header: {
        Text("Library")
      }
      Section(isExpanded: isOpen(.ratings)) {
        ForEach(PhotoSource.ratings, id: \.self) { RatingRow(source: $0).badge(library.counts[$0] ?? 0) }
      } header: {
        Text("Ratings")
      }
      if !library.years.isEmpty {
        Section(isExpanded: isOpen(.date)) {
          ForEach(library.years) { YearRow(library: library, year: $0) }
        } header: {
          Text("Date")
        }
      }
      Section(isExpanded: isOpen(.albums)) {
        ForEach(library.albums) { AlbumRow(model: model, album: $0) }
        if let naming = model.naming, naming.album == nil { AlbumNameField(model: model, naming: naming.id, name: naming.name).id(naming.id) }
      } header: {
        AlbumsHeader(model: model)
      }
      if !library.folders.isEmpty {
        Section(isExpanded: isOpen(.folders)) {
          ForEach(library.folders) { folder in
            FolderRow(folder: folder, detail: library.details[folder.path], state: library.states[folder.id] ?? .present)
              .contextMenu {
                ShowFolderInFinderItem(model: model, path: folder.path)
                if library.states[folder.id] ?? .present != .present {
                  Button("Locate Folder…") { model.choose(.missingFolder(folder.path)) }
                }
                Button(FolderRows.removeTitle) { model.folderRows.remove(folder.path) }
              }
              .tag(folder.source)
          }
        } header: {
          Text("Folders")
        }
      }
    }
    .listStyle(.sidebar)
  }

  private func isOpen(_ section: SidebarSection) -> Binding<Bool> {
    Binding { model.openSections.contains(section) } set: { model.setOpen(section, $0) }
  }
}

/// as many stars, after a sign that the photos with more are listed too. the
/// most there are has it as well, so that the stars line up
private struct RatingRow: View {
  let source: PhotoSource

  var body: some View {
    if case .rated(let stars) = source {
      (0..<stars).reduce(Text("\(Image(systemName: "greaterthanorequalto.circle.fill")) ")) { text, _ in Text("\(text)\(Image(systemName: "star.fill"))") }
        .lineLimit(1)
        .foregroundStyle(.secondary)
        .help(source.title)
        .accessibilityLabel(source.title)
    }
  }
}

private struct YearRow: View {
  let library: LibraryBrowser
  let year: PhotoYear

  var body: some View {
    DisclosureGroup(isExpanded: Binding(get: { library.openYears.contains(year.year) }, set: { library.setOpen($0, year: year.year) })) {
      ForEach(year.months) { month in
        Text(PhotoYear.name(ofMonth: month.month)).badge(month.count)
          .accessibilityLabel(month.source.title)
          .tag(month.source)
      }
    } label: {
      Label(year.source.title, systemImage: year.source.symbol).badge(year.count)
        .tag(year.source)
    }
  }
}

/// in the File menu: what a folder's row has in its context menu, for the one
/// chosen in the sidebar. a view of its own, as DeselectItem
struct RemoveFolderItem: View {
  let model: EditorModel

  var body: some View {
    let folder = model.library.folder(model.library.selection)
    Button(FolderRows.removeTitle) { if let folder { model.folderRows.remove(folder.path) } }
      .disabled(folder == nil)
  }
}

private struct FolderRow: View {
  let folder: SavedFolder
  /// where it is, for one of several with its name
  let detail: String?
  let state: FileState

  var body: some View {
    // a style set on a row in the foreground's color too left it bright in a
    // window in the background, where the system dims the others
    if state == .present { row } else { row.foregroundStyle(.secondary) }
  }

  private var row: some View {
    Label {
      // one text, so that a narrow sidebar cuts the end off, not the name
      Text("\(folder.name)\(Text(detail.map { "  \($0)" } ?? "").foregroundStyle(.secondary))")
        .lineLimit(1)
    } icon: {
      Image(systemName: state.folderSymbol)
    }
    .badge(folder.count)
    .help(state.note.map { "\(folder.path)\n\($0)" } ?? folder.path)
    .accessibilityValue(state.note ?? "")
  }
}

private extension FileState {
  var folderSymbol: String {
    switch self {
    case .present: "folder"
    case .missing: "questionmark.folder"
    case .offline: "externaldrive.badge.xmark"
    }
  }
  /// what is wrong with a folder
  var note: String? {
    switch self {
    case .present: nil
    case .missing: "The folder was moved, renamed or deleted."
    case .offline: "Its disk isn’t connected."
    }
  }
}

extension EditorModel {
  func setOpen(_ section: SidebarSection, _ open: Bool) {
    guard openSections.contains(section) != open else { return }
    if open { openSections.insert(section) } else { openSections.remove(section) }
    section.save(open: open)
  }
}

extension PhotoSource {
  var symbol: String {
    switch self {
    case .all: "photo.on.rectangle"
    case .picked: "flag"
    case .rejected: "flag.slash"
    case .recentlyAdded: "clock"
    case .rated: "star"
    case .year, .month: "calendar"
    case .folder: "folder"
    case .album: "rectangle.stack"
    case .added: "square.and.arrow.down"
    }
  }
}

extension EditorModel {
  /// the left or right arrow key in the sidebar's list. false: the chosen row is
  /// in no tree, or out of sight, and the key is for the photos
  func moveInTree(_ arrow: TreeRow<PhotoSource>.Arrow, in list: NSTableView) -> Bool {
    guard openSections.contains(.date), let row = library.dateRow(of: library.selection) else { return false }
    switch row.tree.move(arrow) {
    case .open: library.setOpen(true, year: row.year)
    case .close: library.setOpen(false, year: row.year)
    case .choose(let source):
      // the list scrolls to a row chosen by its own keys only
      if let list = list as? NSOutlineView, let item = list.item(atRow: list.selectedRow) {
        list.scrollRowToVisible(arrow == .left ? list.row(forItem: list.parent(forItem: item)) : list.selectedRow + 1)
      }
      choose(source)
    case .stay: break
    }
    return true
  }
}
