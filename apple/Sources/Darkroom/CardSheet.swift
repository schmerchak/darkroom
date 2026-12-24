import AppKit
import DarktableKit
import SwiftUI

/// photos on a memory card: copied to the Mac, and to a backup, or added where
/// they are
struct CardSheet: View {
  let model: EditorModel
  @Bindable var offer: CardOffer
  private enum Choosing { case folder, backup }
  @State private var choosing = Choosing.folder
  @State private var isChoosing = false

  var body: some View {
    VStack(spacing: 0) {
      // a sheet does not show its navigation title
      Text("Copy Photos from “\(offer.name)”")
        .font(.headline)
        .lineLimit(1)
        .truncationMode(.middle)
        .padding([.horizontal, .top], 20)
      Form {
        Section {
          FolderChoice(title: "Copy to", path: offer.settings.folder) { choose(.folder) }
          Picker("Organize", selection: $offer.settings.organize) {
            Text("By Date").tag(CardOrganize.byDate)
            Text("Into One Folder").tag(CardOrganize.oneFolder)
          }
        } footer: {
          if let problem = offer.problem { warning(problem) }
        }
        Section {
          Toggle("Also Back Up", isOn: backsUp)
          if offer.settings.backsUp { FolderChoice(title: "Back up to", path: offer.settings.backupFolder) { choose(.backup) } }
        } footer: {
          if let problem = offer.backupProblem { warning(problem) }
        }
        Section {
          contents
        } footer: {
          if let others = offer.files?.others, others > 0 {
            Footnote(text: others == 1 ? "1 other file, such as a video, isn’t copied." : "\(others) other files, such as videos, aren’t copied.")
          }
        }
      }
      .formStyle(.grouped)
      .scrollDisabled(true)

      HStack {
        Button("Add Without Copying") { model.addWithoutCopying(offer) }
          .help("The photos stay on the card, and edits are saved there")
        Spacer()
        Button("Cancel", role: .cancel) { model.closeCard() }
          .keyboardShortcut(.cancelAction)
        Button("Copy") { model.copyCard(offer) }
          .keyboardShortcut(.defaultAction)
          .disabled(!offer.canCopy || model.copying.isRunning)
      }
      .padding([.horizontal, .bottom], 20)
      .padding(.top, 4)
    }
    .frame(width: 440)
    .fixedSize(horizontal: false, vertical: true)
    .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) { result in
      guard case .success(let url) = result else { return }
      switch choosing {
      case .folder: offer.settings.folder = url.path
      case .backup: offer.settings.backupFolder = url.path
      }
    }
    .fileDialogDefaultDirectory(URL(filePath: (choosing == .folder ? nil : offer.settings.backupFolder) ?? offer.settings.folder))
    .fileDialogConfirmationLabel("Choose")
    // a drive that is connected now may be the one that was missing
    .onReceive(Self.volumes(NSWorkspace.didMountNotification)) { _ in offer.check() }
    .onReceive(Self.volumes(NSWorkspace.didUnmountNotification)) { _ in offer.check() }
  }

  private static func volumes(_ name: Notification.Name) -> NotificationCenter.Publisher {
    NSWorkspace.shared.notificationCenter.publisher(for: name)
  }

  /// turned on for the first time, it asks for the folder
  private var backsUp: Binding<Bool> {
    Binding { offer.settings.backsUp } set: { on in
      offer.settings.backsUp = on
      if on, offer.settings.backupFolder == nil { choose(.backup) }
    }
  }

  private func choose(_ what: Choosing) {
    choosing = what
    isChoosing = true
  }

  @ViewBuilder private var contents: some View {
    if let files = offer.files {
      if files.groups.isEmpty {
        Text("No photos found").foregroundStyle(.secondary)
      } else {
        LabeledContent(files.photos.photos, value: files.size.formatted(.byteCount(style: .file)))
        if offer.settings.organize == .byDate {
          let folders = files.folders(.byDate)
          let rows = VStack(spacing: 6) {
            ForEach(folders) { folder in
              LabeledContent {
                Text(folder.photos.formatted()).monospacedDigit()
              } label: {
                Label(folder.path, systemImage: "folder")
              }
            }
          }
          // a long trip's days scroll
          if folders.count > 6 { ScrollView { rows }.frame(height: 140) } else { rows }
        }
      }
    } else if offer.reading.count > 0 {
      ProgressView(value: Double(offer.reading.done), total: Double(offer.reading.count)) {
        Text("Reading dates: \(offer.reading.done) of \(offer.reading.count)").monospacedDigit()
      }
    } else {
      HStack {
        ProgressView().controlSize(.small)
        Text("Looking for photos…")
      }
    }
  }

  private func warning(_ text: String) -> some View {
    Label(text, systemImage: "exclamationmark.triangle")
      .font(.callout)
      .frame(maxWidth: .infinity, alignment: .leading)
  }

}

/// a folder in a sheet, and the button that chooses another
struct FolderChoice: View {
  let title: String
  let path: String?
  let choose: () -> Void

  var body: some View {
    LabeledContent(title) {
      HStack {
        Text(path.map { FileManager.default.displayName(atPath: $0) } ?? "None")
          .lineLimit(1)
          .truncationMode(.middle)
          .help(path ?? "")
        Button("Choose…", action: choose)
      }
    }
  }
}

/// what a sheet says under a section
struct Footnote: View {
  let text: String

  var body: some View {
    Text(text)
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension CardOffer {
  /// what keeps the photos from being copied
  var problem: String? {
    if isCardGone { return "The card was removed." }
    let name = FileManager.default.displayName(atPath: settings.folder)
    return switch trouble {
    case nil, .sameFolder: nil
    case .missing: "“\(name)” can’t be found. Connect its drive, or choose another folder."
    case .notWritable: "You can’t save files in “\(name)”. Choose another folder."
    case .onCard: "“\(name)” is on the card. Choose a folder on another disk."
    case .noRoom(let room): "There isn’t enough room in “\(name)”: \(Self.sizes(room))."
    }
  }

  /// what is wrong with the backup. the photos can be copied without
  var backupProblem: String? {
    guard settings.backsUp else { return nil }
    guard let folder = settings.backupFolder else { return "Choose a folder for the backup." }
    let name = FileManager.default.displayName(atPath: folder)
    return switch backupTrouble {
    case nil: isBackupOnSameDisk ? "The backup is on the same disk as the photos. It won’t help if that disk fails." : nil
    case .missing: "“\(name)” can’t be found. Connect its drive, or the photos are copied without a backup."
    case .notWritable: "You can’t save files in “\(name)”. The photos are copied without a backup."
    case .onCard: "“\(name)” is on the card. Choose a folder on another disk."
    case .sameFolder: "The photos are copied to this folder already. Choose another one."
    case .noRoom(let room): "There isn’t enough room in “\(name)”: \(Self.sizes(room)). Some files won’t be backed up."
    }
  }

  private static func sizes(_ room: CardRoom) -> String {
    "\(room.needed.formatted(.byteCount(style: .file))) needed, \(room.free.formatted(.byteCount(style: .file))) free"
  }
}

/// a card being copied, and then whether it can go
struct CardNote: View {
  let model: EditorModel

  var body: some View {
    let copying = model.copying
    Group {
      switch copying.phase {
      case .idle: EmptyView()
      case .running(let done, let count, let fraction):
        CornerNote {
          ProgressView(value: fraction) {
            Text("Copying \(min(done + 1, count)) of \(count.files)…").monospacedDigit()
          }
          .frame(width: 220)
          StopButton(title: "Cancel", help: "Stop copying. Files already copied stay.") { copying.cancel() }
        }
      case .finished(let report, let card):
        CornerNote {
          VStack(alignment: .leading, spacing: 4) {
            Text(report.headline(card: card)).fontWeight(.semibold)
            ForEach(report.details, id: \.self) { Text($0).foregroundStyle(.secondary) }
          }
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: 380, alignment: .leading)
          .textSelection(.enabled)
          if !report.problems.isEmpty { FailuresButton(failures: report.problems) }
          if let source = report.library.source, source != model.library.selection { Button("Show") { model.show(source) } }
          CloseButton { copying.dismissNote() }
        }
      }
    }
    .animation(.default, value: copying.isRunning)
    .animation(.default, value: copying.phase == .idle)
  }
}
