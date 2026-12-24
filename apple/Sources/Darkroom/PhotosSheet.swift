import DarktableKit
import PhotosUI
import SwiftUI

/// photos chosen in the system's picker, and then where their originals go
struct PhotosSheet: View {
  let model: EditorModel
  let offer: PhotosOffer
  @State private var choosesFolder = false

  var body: some View {
    if let ids = offer.ids { form(ids) } else {
      PhotosChoice { ids in if ids.isEmpty { model.closePhotos() } else { offer.choose(ids) } }
        .frame(width: 860, height: 620)
    }
  }

  private func form(_ ids: [String]) -> some View {
    @Bindable var to = offer.to
    return VStack(spacing: 0) {
      // a sheet does not show its navigation title
      Text("Import \(ids.count.photos) from Photos")
        .font(.headline)
        .padding([.horizontal, .top], 20)
      Form {
        Section {
          FolderChoice(title: "Copy to", path: to.settings.folder) { choosesFolder = true }
          Picker("Organize", selection: $to.settings.organize) {
            Text("By Date").tag(CardOrganize.byDate)
            Text("Into One Folder").tag(CardOrganize.oneFolder)
          }
        } footer: {
          Footnote(text: to.problem ?? "The originals are copied, without edits made in Photos. Originals in iCloud are downloaded first. Nothing changes in Photos.")
        }
      }
      .formStyle(.grouped)
      .scrollDisabled(true)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { model.closePhotos() }
          .keyboardShortcut(.cancelAction)
        Button("Import") { model.importPhotos(offer) }
          .keyboardShortcut(.defaultAction)
          .disabled(!offer.canImport)
      }
      .padding([.horizontal, .bottom], 20)
      .padding(.top, 4)
    }
    .frame(width: 440)
    .fixedSize(horizontal: false, vertical: true)
    .fileImporter(isPresented: $choosesFolder, allowedContentTypes: [.folder]) { result in
      if case .success(let url) = result { to.settings.folder = url.path }
    }
    .fileDialogDefaultDirectory(URL(filePath: to.settings.folder))
    .fileDialogConfirmationLabel("Choose")
  }
}

/// the system's picker, for which photos only: the files it hands over have
/// the edits made in Photos in them
private struct PhotosChoice: NSViewControllerRepresentable {
  let chosen: ([String]) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(chosen) }

  func makeNSViewController(context: Context) -> PHPickerViewController {
    // it tells which photo was chosen only if it is given the library
    var configuration = PHPickerConfiguration(photoLibrary: .shared())
    configuration.selectionLimit = 0
    // Live Photos are among them
    configuration.filter = .images
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = context.coordinator
    return picker
  }

  func updateNSViewController(_ picker: PHPickerViewController, context: Context) {}

  final class Coordinator: PHPickerViewControllerDelegate {
    let chosen: ([String]) -> Void
    init(_ chosen: @escaping ([String]) -> Void) { self.chosen = chosen }
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
      chosen(results.compactMap(\.assetIdentifier))
    }
  }
}

/// photos on their way from Photos, and then what came of it
struct PhotosNote: View {
  let model: EditorModel

  var body: some View {
    let importing = model.photosImport
    Group {
      switch importing.phase {
      case .idle: EmptyView()
      case .running(let done, let count, let fraction):
        CornerNote {
          ProgressView(value: fraction) {
            Text(importing.isStopping ? "Stopping…" : "Importing \(min(done + 1, count)) of \(count)…").monospacedDigit()
          }
          .frame(width: 220)
          StopButton(title: "Stop", help: "Stop importing. Photos already imported stay.") { importing.cancel() }
        }
      case .finished(let report):
        CornerNote {
          Text(report.summary)
          if !report.problems.isEmpty { FailuresButton(failures: report.problems) }
          if let source = report.library.source, source != model.library.selection { Button("Show") { model.show(source) } }
          CloseButton { importing.dismissNote() }
        }
      }
    }
    .animation(.default, value: importing.isRunning)
    .animation(.default, value: importing.phase == .idle)
  }
}
