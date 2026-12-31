import AppKit
import DarktableKit
import SwiftUI
import UniformTypeIdentifiers

/// in the Image menu, for a photo whose file is not where it was
struct LocateItem: View {
  let model: EditorModel

  var body: some View {
    Button(PhotoLocating.title) { model.locate(nil) }
      .disabled(!model.canLocate(nil))
  }
}

/// in the File menu: what a folder's row has in its context menu
struct LocateFolderItem: View {
  let model: EditorModel

  var body: some View {
    let folder = model.library.folder(model.library.selection)
    Button("Locate Folder…") { if let folder { model.choose(.missingFolder(folder.path)) } }
      .disabled(folder.map { model.library.states[$0.id] ?? .present == .present } ?? true)
  }
}

extension EditorModel.Choosing {
  var isOne: Bool {
    switch self {
    case .files, .folder: false
    case .missing, .missingFolder: true
    }
  }
  var types: [UTType] {
    switch self {
    case .files: [.image, .rawImage, .folder]
    case .folder, .missingFolder: [.folder]
    case .missing: [.image, .rawImage]
    }
  }
  /// what the panel asks for
  var message: String? {
    switch self {
    case .files, .folder: nil
    case .missing(_, let path): "Choose where “\((path as NSString).lastPathComponent)” is now."
    case .missingFolder(let path): "Choose where the folder “\((path as NSString).lastPathComponent)” is now."
    }
  }
  /// where the panel starts: as near to the old place as there is something
  var start: URL? {
    guard case .missing(_, let path) = self else {
      guard case .missingFolder(let path) = self else { return nil }
      return Self.nearest(path)
    }
    return Self.nearest(path)
  }
  private static func nearest(_ path: String) -> URL? {
    var path = (path as NSString).deletingLastPathComponent
    while path.count > 1, !FileManager.default.fileExists(atPath: path) { path = (path as NSString).deletingLastPathComponent }
    return path.count > 1 ? URL(filePath: path) : nil
  }
}

extension EditorModel {
  /// `only` as in `targets`: one photo, as far as is known without its file
  func canLocate(_ only: Int?) -> Bool {
    guard only != nil || canRemove && severalSelected == nil else { return false }
    return !subject(only).hasFile
  }

  func locate(_ only: Int?) {
    guard window?.attachedSheet == nil, let photo = targets(only).first else { return }
    Task {
      guard let path = await Task.detached(operation: { PhotoLibrary.path(of: photo) }).value else { return }
      choose(.missing(photo, path))
    }
  }

  /// what the open panel was for
  func chosen(_ urls: [URL]) {
    guard let url = urls.first else { return }
    switch choosing {
    case .files, .folder: open(urls)
    case .missing(let photo, _): locate(photo, at: url)
    case .missingFolder(let path): locating.locate(folder: path, at: url)
    }
  }

  private func locate(_ photo: Int, at url: URL) {
    Task {
      guard let doubt = await PhotoLocating.doubt(photo, url) else { return locating.locate(photo, at: url) }
      fail("“\(doubt.fileName)” may be another photo.", doubt.message, AlertAction("Use This File") { [locating] in
        locating.locate(photo, at: url, isOther: true)
      })
    }
  }

  func tellLocating() {
    let line = notifications.line()
    locating.onWorking = { line.running("Looking for missing photos…") }
    locating.onFinished = { [weak locating] report in
      line.ended(.init(report.summary, isProblem: report.isProblem, failures: report.failures, offers: report.again.map { step in
        [.init("Try Again", applies: { step.isStuck }) { locating?.undo(step) }]
      } ?? []))
    }
  }

  /// missing photos whose files are there, and only the user can say what they are
  func tellUnclear() {
    locating.onUnclear = { [weak self] question, step in
      guard let self else { return }
      let asked = step.asked, isOpen = { @MainActor in step.isUnclear && step.asked == asked }
      notifications.post(.init(question.text, details: question.details, isProblem: true, offers: [
        .init(question.use, help: "The missing photos get these files, with their edits. You can undo this.", applies: isOpen) { [weak self] in
          guard let self else { return }
          locating.use(step)
          // the other copies are new photos then
          Task {
            await self.locating.finished()
            self.newPhotos.look()
          }
        },
        .init(question.add, help: "The files are other photos: add them without the edits.", applies: isOpen) { [weak self] in
          self?.locating.separate(step) { self?.add($0) }
        },
      ]))
    }
    newPhotos.onUnclear = { [locating] in locating.ask($0) }
  }

  /// photos that were moved in the Finder: nobody asked, so that it can be undone here
  func found(_ located: [RelocatedPhoto]) {
    let step = locating.found(located)
    notifications.post(.init(located.count == 1 ? "1 moved photo was found." : "\(located.count.formatted()) moved photos were found.", offers: [
      .init("Undo", help: "The photos are missing again, and you choose what their files are.", applies: { !step.isUndone }) { [locating] in locating.undo(step) },
    ]))
  }
}

private extension PhotoLocating.Doubt {
  var message: String {
    func told(_ date: Date?) -> String {
      guard let date else { return "has no capture time" }
      var style = Date.FormatStyle(date: .abbreviated, time: .standard)
      style.timeZone = .gmt
      return "was taken \(date.formatted(style))"
    }
    let times = taken == fileTaken ? "Both were taken at the same time, but by different cameras." : "“\(name)” \(told(taken)). “\(fileName)” \(told(fileTaken))."
    return "\(times) If you use it, it gets the edits of “\(name)”."
  }
}
