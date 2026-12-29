import AppKit
import DarktableKit
import SwiftUI

/// a folder of this Mac in the sidebar, and those in it once it is opened
struct MacFolderRow: View {
  let model: EditorModel
  let folder: MacFolder

  var body: some View {
    if !folder.canOpen { label } else {
      DisclosureGroup(isExpanded: Binding(get: { folder.isOpen }, set: { model.setOpen(folder, $0) })) {
        if let trouble = folder.trouble {
          // a row has one line: the rest is in its tooltip, and in the grid once
          // the folder is chosen
          Text("Can’t be opened").foregroundStyle(.secondary)
            .help(trouble.message(for: folder.name))
            .accessibilityHint(trouble.message(for: folder.name))
            .selectionDisabled()
        } else if folder.isSlow {
          Text("Opening…").foregroundStyle(.secondary).selectionDisabled()
        }
        ForEach(folder.folders ?? []) { MacFolderRow(model: model, folder: $0) }
      } label: {
        label
      }
    }
  }

  private var label: some View {
    Label { Text(folder.name).lineLimit(1) } icon: { Image(systemName: folder.kind.symbol) }
      .help(folder.path)
      .contextMenu { ShowFolderInFinderItem(model: model, path: folder.path) }
      .tag(folder.source)
  }
}

private extension MacFolder.Kind {
  var symbol: String {
    switch self {
    case .home: "house"
    case .pictures: "photo.on.rectangle.angled"
    case .drive: "externaldrive"
    case .folder: "folder"
    }
  }
}

/// what the grid says of a folder without photos to show
struct BrowsedMessage: View {
  let browsed: BrowsedFolder

  var body: some View {
    let name = ((browsed.path ?? "") as NSString).lastPathComponent
    if let trouble = browsed.trouble {
      ContentUnavailableView {
        Label("No Photos to Show", systemImage: "folder.badge.questionmark")
      } description: {
        Text(trouble.message(for: name)).foregroundStyle(.readableSecondary)
      }
    } else if browsed.isReading {
      ProgressView().controlSize(.small)
    } else {
      Text("No Photos in This Folder").foregroundStyle(.readableSecondary)
    }
  }
}

/// many photos on their way into the library, as something was done with them
struct AdmissionNote: View {
  let admission: PhotoAdmission

  var body: some View {
    if let progress = admission.progress {
      CornerNote {
        NoteProgress("Adding \(min(progress.done + 1, progress.total)) of \(progress.total) to the library…",
                     done: progress.done, total: progress.total)
      }
    }
  }
}

extension EditorModel {
  func setOpen(_ folder: MacFolder, _ open: Bool) {
    guard open else { return macs.close(folder) }
    Task {
      await macs.open(folder)
      // the one trouble the user can put right, and where
      if folder.trouble == .refused { fail("“\(folder.name)” can’t be opened.", FolderTrouble.refused.message(for: folder.name)) }
    }
  }

  /// the left or right arrow key in the sidebar's list. false: the chosen row is
  /// in no tree, or out of sight, and the key is for the photos
  func moveInTree(_ arrow: TreeRow<PhotoSource>.Arrow, in list: NSTableView) -> Bool {
    let tree: TreeRow<PhotoSource>, setOpen: (Bool) -> Void
    if openSections.contains(.mac), let row = macs.row(of: library.selection) {
      (tree, setOpen) = (row.tree, { self.setOpen(row.folder, $0) })
    } else if openSections.contains(.date), let row = library.dateRow(of: library.selection) {
      (tree, setOpen) = (row.tree, { self.library.setOpen($0, year: row.year) })
    } else {
      return false
    }
    switch tree.move(arrow) {
    case .open: setOpen(true)
    case .close: setOpen(false)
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

  /// the files of the source are read, if it is a folder that is only looked at
  func browse(_ source: PhotoSource) {
    if case .mac(let path, _) = source { browsed.show(path) } else { browsed.leave() }
  }

  /// its files may be others
  func browseAgain() {
    if case .mac(let path, _) = library.selection, browsed.path == path, browsed.trouble != .offline { browsed.show(path) }
  }

  /// a drive came or went
  func drivesChanged() async {
    await macs.readDrives()
    guard case .mac(let path, _) = library.selection, browsed.path == path else { return }
    if !macs.hasDrive(of: path) { browsed.lostDisk() } else if browsed.trouble != nil { browsed.show(path) }
  }

  func notAdmitted(_ failures: [FileFailure]) {
    guard let first = failures.first else { return }
    if failures.count == 1 {
      fail("“\(first.name)” couldn’t be added to the library.", first.reason)
    } else {
      fail("\(failures.count) photos couldn’t be added to the library.", failures.prefix(5).map { "\($0.name): \($0.reason)" }.joined(separator: "\n"))
    }
  }
}
