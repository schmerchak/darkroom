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
      Section("Library") {
        ForEach([PhotoSource.all, .picked, .rejected, .recentlyAdded] + (library.lastImport.map { [$0] } ?? []), id: \.self) { source in
          Label(source.title, systemImage: source.symbol).badge(library.counts[source] ?? 0)
        }
      }
      Section {
        ForEach(library.albums) { AlbumRow(model: model, album: $0) }
        if let naming = model.naming, naming.album == nil { AlbumNameField(model: model, naming: naming.id, name: naming.name).id(naming.id) }
      } header: {
        HStack {
          Text("Albums")
          Spacer()
          // where the rows' counts end: the list insets those, but no header,
          // whose standard padding is 0
          NewAlbumButton(model: model).padding(.trailing, 16)
        }
      }
      if !library.folders.isEmpty {
        Section("Folders") {
          ForEach(library.folders) { folder in
            FolderRow(folder: folder, detail: library.details[folder.path], state: library.states[folder.id] ?? .present)
              .tag(PhotoSource.folder(folder.id))
          }
        }
      }
      Section("This Mac") {
        ForEach(model.macs.roots) { MacFolderRow(model: model, folder: $0) }
      }
    }
    .listStyle(.sidebar)
  }
}

private struct FolderRow: View {
  let folder: LibraryFolder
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

extension PhotoSource {
  var title: String {
    switch self {
    case .all: "All Photos"
    case .picked: "Picked"
    case .rejected: "Rejected"
    case .recentlyAdded: "Recently Added"
    case .folder, .album: ""
    case .mac(let path, _): (path as NSString).lastPathComponent
    case .added: "Last Import"
    }
  }
  var symbol: String {
    switch self {
    case .all: "photo.on.rectangle"
    case .picked: "flag"
    case .rejected: "flag.slash"
    case .recentlyAdded: "clock"
    case .folder, .mac: "folder"
    case .album: "rectangle.stack"
    case .added: "square.and.arrow.down"
    }
  }
}
