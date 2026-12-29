import DarktableKit
import SwiftUI

/// what each feature tells of its work behind the window, and what the user can
/// do about it from there. a new one has a line here, or posts a message
extension EditorModel {
  func tellNotifications() {
    let all = notifications
    all.onNews = { text, isProblem in
      var said = AttributedString(text)
      said.accessibilitySpeechAnnouncementPriority = isProblem ? .high : .default
      AccessibilityNotification.Announcement(said).post()
    }

    let removed = all.line()
    removing.onProgress = { [removing] in
      guard let progress = $0 else { return removed.ended() }
      // undone half way it could not be told what is where
      removed.running(progress.summary, fraction(progress.done, progress.total), stop: progress.isBack ? nil : .init(
        help: progress.kind == .trash ? "Stop. Photos already in the Trash stay there." : "Stop. Photos already removed stay removed.",
        perform: removing.stop))
    }
    removing.onTrouble = { [removing] in
      guard let trouble = $0 else { return }
      removed.ended(.init(trouble.summary, isProblem: true, failures: trouble.total > 1 ? trouble.failures : [], offers: !trouble.canGoOn ? [] : [
        .init("Remove Anyway", help: "Remove from the library, with edits saved nowhere else. You can undo this until you quit.",
              applies: { removing.trouble == trouble }, perform: removing.removeAnyway),
      ]))
    }

    let pasted = all.line()
    pasting.onProgress = { [pasting] in
      guard let progress = $0 else { return pasted.ended() }
      pasted.running(progress.summary, fraction(progress.done, progress.total),
                     stop: progress.isBack ? nil : .init(help: "Stop. Photos already pasted into keep the settings.", perform: pasting.stop))
    }
    pasting.onTrouble = {
      guard let trouble = $0 else { return }
      pasted.ended(.init(trouble.summary, isProblem: true, failures: trouble.failures.count > 1 ? trouble.failures : []))
    }

    let albumed = all.line()
    albums.onProgress = {
      guard let progress = $0 else { return albumed.ended() }
      albumed.running(progress.summary, fraction(progress.done, progress.total))
    }
    albums.onTrouble = { if let trouble = $0 { albumed.ended(.init(trouble, isProblem: true)) } }

    let admitted = all.line()
    admission.onProgress = {
      guard let progress = $0 else { return admitted.ended() }
      admitted.running("Adding \(min(progress.done + 1, progress.total)) of \(progress.total) to the library…", fraction(progress.done, progress.total))
    }

    let added = all.line()
    adding.onPhase = { [weak self, adding] in
      switch $0 {
      case .idle: added.ended()
      case .running(let done, let found, let isLooking):
        let isCounting = isLooking || found == 0
        added.running(isCounting ? "Looking for photos…" : "Adding \(min(done + 1, found)) of \(found)…", isCounting ? nil : fraction(done, found),
                      stop: .init("Cancel", help: "Stop adding. Photos already added stay.", perform: adding.cancel))
      case .finished(let report):
        added.ended(.init(report.summary, isProblem: !report.failures.isEmpty, failures: report.failures, offers: self?.offers(of: report) ?? []))
      }
    }

    let copied = all.line()
    copying.onPhase = { [weak self, copying] in
      switch $0 {
      case .idle: copied.ended()
      case .running(let done, let count, let fraction):
        copied.running("Copying \(min(done + 1, count)) of \(count.files)…", fraction,
                       stop: .init("Cancel", help: "Stop copying. Files already copied stay.", perform: copying.cancel))
      case .finished(let report, let card):
        copied.ended(.init(report.headline(card: card), details: report.details,
                           isProblem: !report.isSafeToEject || report.notBackedUp > 0 || !report.problems.isEmpty,
                           failures: report.problems, offers: self?.offers(of: report.library) ?? []))
      }
    }

    let imported = all.line()
    photosImport.onPhase = { [weak self, photosImport] in
      switch $0 {
      case .idle: imported.ended()
      case .running(let done, let count, let fraction):
        imported.running(photosImport.isStopping ? "Stopping…" : "Importing \(min(done + 1, count)) of \(count)…", fraction,
                         stop: .init(help: "Stop importing. Photos already imported stay.", perform: photosImport.cancel))
      case .finished(let report):
        imported.ended(.init(report.summary, isProblem: !report.problems.isEmpty, failures: report.problems,
                             offers: self?.offers(of: report.library) ?? []))
      }
    }

    let exported = all.line()
    export.onPhase = { [weak self, export] in
      switch $0 {
      case .idle: exported.ended()
      case .running(let done, let count):
        exported.running(count > 1 ? "Exporting \(min(done + 1, count).formatted()) of \(count.formatted())…" : "Exporting…",
                         count > 1 ? fraction(done, count) : nil,
                         stop: .init("Stop Export", help: "Stop. Photos already exported stay.", perform: export.cancel))
      case .finished(let result):
        let problems = result.problems
        // the only one has its alert
        guard result.images.count > 1 || problems.isEmpty else { return exported.ended() }
        // a template may spread them over many folders, each a window of the
        // Finder: the first one's then
        let folder = result.files.first.map { ($0 as NSString).deletingLastPathComponent }
        let files = result.files.filter { ($0 as NSString).deletingLastPathComponent == folder }
        exported.ended(.init(result.summary(toPhotos: export.isToPhotos), isProblem: !problems.isEmpty, failures: problems.count > 1 ? problems : [],
                             offers: files.isEmpty ? [] : [.init(FinderFiles.title, files: files) { self?.showInFinder(files: files) }]))
      }
    }
  }

  /// what was added, unless it is listed already or its folder is gone
  func offers(of report: AddReport) -> [Notifications.Offer] {
    // its row may come only once the library is read again
    guard report.source != nil || library.source(of: report) != nil else { return [] }
    return [.init("Show", applies: { [weak self] in
      guard let library = self?.library, let source = library.source(of: report), library.selection != source else { return false }
      if case .folder = source { return library.folder(source) != nil }
      return true
    }) { [weak self] in if let self, let source = library.source(of: report) { show(source) } }]
  }
}

private func fraction(_ done: Int, _ total: Int) -> Double { Double(done) / Double(max(total, 1)) }

extension AddReport {
  /// "312 photos added. 5 were already in the library. 2 couldn’t be added."
  var summary: String {
    if wasFound { return added.count == 1 ? "1 new photo added." : "\(added.count.formatted()) new photos added." }
    var parts: [String] = []
    if isCanceled { parts.append("Canceled.") }
    if added.isEmpty && known.isEmpty && failures.isEmpty {
      if !isCanceled { parts.append("No photos found.") }
      return parts.joined(separator: " ")
    }
    if !added.isEmpty || known.isEmpty && failures.isEmpty { parts.append("\(added.count.photos) added.") }
    if !known.isEmpty {
      parts.append(known.count == 1 ? "1 was already in the library." : "\(known.count) were already in the library.")
    }
    if !failures.isEmpty { parts.append("\(failures.count) couldn’t be added.") }
    return parts.joined(separator: " ")
  }
}
