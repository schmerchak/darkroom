import AppKit
import DarktableKit
import SwiftUI

/// a folder of this Mac in the sidebar, and those in it once it is opened
struct MacFolderRow: View {
  let model: EditorModel
  let folder: MacFolder

  var body: some View {
    // that it has no folders is known once it was opened
    if folder.folders?.isEmpty == true, folder.trouble == nil { label } else {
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
        ProgressView(value: Double(progress.done), total: Double(progress.total)) {
          Text("Adding \(min(progress.done + 1, progress.total)) of \(progress.total) to the library…").monospacedDigit()
        }
        .frame(width: 240)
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
