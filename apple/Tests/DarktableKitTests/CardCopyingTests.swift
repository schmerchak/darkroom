import Foundation
import Synchronization
import Testing
@testable import DarktableKit

@MainActor struct CardCopyingTests {
  let root = emptyFolder("card-copying")
  var card: URL { root.appending(path: "card") }
  var mac: URL { root.appending(path: "mac") }
  var backup: URL { root.appending(path: "backup") }

  init() throws {
    for name in ["mac", "backup", "settings"] { try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true) }
    for i in 0..<6 { makeFile(card.appending(path: "DCIM/\(i).ARW"), String(repeating: "\(i)", count: 3000)) }
  }

  func settings(backsUp: Bool = false) -> CardSettings {
    var settings = CardSettings(folder: mac.path)
    (settings.backsUp, settings.backupFolder) = (backsUp, backup.path)
    return settings
  }
  func offer(_ settings: CardSettings) -> CardOffer {
    settings.save(in: root.appending(path: "settings"))
    return CardOffer([card], on: [Card(root: card.path, name: "CARD")], settingsIn: root.appending(path: "settings")) { _ in "2026:12:24 10:00:00" }
  }

  @Test func theOfferTellsWhatIsWrongBeforeItStarts() async {
    let offer = offer(settings(backsUp: true))
    #expect(!offer.canCopy)
    await offer.read()
    await until { !offer.isChecking }
    // the tests' card is a folder on the Mac's disk
    #expect(offer.trouble == .onCard && !offer.canCopy)
    #expect(offer.files?.photos == 6 && offer.files?.folders(.byDate) == [.init(path: "2026/2026-12-24", photos: 6)])
    offer.settings.folder = "/not/there"
    offer.settings.backupFolder = "/not/there/either"
    #expect(offer.isChecking)
    await until { !offer.isChecking }
    #expect(offer.trouble == .missing && offer.backupTrouble == .missing && !offer.isCardGone)
    #expect(CardSettings(in: root.appending(path: "settings")) == offer.settings)
    // a backup that is off is no trouble
    offer.settings.backsUp = false
    await until { !offer.isChecking }
    #expect(offer.backupTrouble == nil && offer.backup == nil)
    try? FileManager.default.removeItem(at: card)
    offer.check()
    await until { !offer.isChecking }
    #expect(offer.isCardGone && !offer.canCopy)
  }

  @Test func theBackupsPhotosAreNoted() async {
    let saved = SavedFolders(in: root.appending(path: "settings")), offer = offer(settings(backsUp: true))
    await offer.read()
    saved.change { $0.places = [] }
    let copying = CardCopying(disk: MacDisk(), saved: saved) { _ in
      // from before the first of them
      #expect(saved.change { $0.writing.map(\.folder) } == [root.appending(path: "backup").path])
      return .added(photo: 1, folder: 1)
    }
    #expect(copying.copy(offer.files!, by: offer.settings, card: "CARD"))
    await copying.finished()
    let notes = saved.change { $0.notes }
    #expect(saved.change { $0.writing.isEmpty } && notes.count == 6 && notes.keys.allSatisfy { $0.hasPrefix(backup.path + "/2026/") })
  }

  @Test func settingsAtFirst() {
    let settings = CardSettings(in: root.appending(path: "none"))
    #expect(settings.organize == .byDate && !settings.backsUp && settings.folder == URL.picturesDirectory.path)
  }

  @Test func photosEnterTheLibraryFromTheMacsCopy() async {
    let added = Mutex<[String]>([])
    let copying = CardCopying(disk: MacDisk()) { path in
      #expect(FileManager.default.fileExists(atPath: path))
      return added.withLock { $0.append(path); return .added(photo: $0.count, folder: 1) }
    }
    var reports: [CardReport] = []
    copying.onFinished = { reports.append($0) }
    let files = CardFiles(in: [card], time: { _ in nil })
    #expect(copying.copy(files, by: settings(backsUp: true), card: "CARD") && copying.isRunning)
    // one at a time
    #expect(!copying.copy(files, by: settings(), card: "CARD"))
    await copying.finished()
    #expect(reports.count == 1 && reports[0].isSafeToEject && reports[0].library.added.count == 6 && reports[0].backedUp == 6)
    #expect(added.withLock { $0.allSatisfy { $0.hasPrefix(mac.path + "/") } })
    #expect(reports[0].library.lastImport != nil && copying.phase == .finished(reports[0], card: "CARD"))
  }

  @Test func cancelKeepsWhatIsThere() async {
    let copying = CardCopying(disk: MacDisk()) { _ in .added(photo: 1, folder: 1) }
    copying.copy(CardFiles(in: [card], time: { _ in nil }), by: settings(), card: "CARD")
    #expect(copying.copyingFrom == "CARD")
    copying.cancel()
    // quitting need not ask any more
    #expect(copying.isRunning && copying.copyingFrom == nil)
    await copying.finished()
    guard case .finished(let report, _) = copying.phase else { Issue.record("not finished"); return }
    #expect(report.stop == .canceled && report.copied + report.left == 6)
  }

  @Test func whatTheEndSays() {
    var report = CardReport()
    (report.files, report.copied, report.skipped, report.isOnDisk) = (12, 10, 2, true)
    #expect(report.headline(card: "NIKON") == "All photos are copied and checked. Safe to eject “NIKON”.")
    #expect(report.details == ["10 files copied, 2 already there."])
    (report.hasBackup, report.backedUp, report.backupTrouble) = (true, 9, .gone)
    #expect(report.headline(card: "NIKON") == "All photos are copied and checked. Safe to eject “NIKON”, but 3 files are NOT backed up.")
    (report.undated, report.others) = (1, 4)
    #expect(report.details == ["10 files copied, 9 backed up, 2 already there.", "The backup drive was not connected, or was removed.",
                               "1 photo has no capture date: the file’s date was used.", "4 other files, such as videos, were not copied."])
    // anything less never says it is safe
    var worse: [CardReport] = []
    for stop in [CardReport.Stop.canceled, .cardGone, .diskGone, .diskFull] {
      var one = report
      (one.stop, one.copied, one.left) = (stop, 4, 6)
      #expect(one.headline(card: "NIKON").contains("6 files are only on the card."))
      worse.append(one)
    }
    var failed = report, unsure = report, closed = report
    (failed.copied, failed.failures) = (9, [FileFailure(path: "/a", reason: "b")])
    unsure.isOnDisk = false
    closed.failures = [FileFailure(path: "/DCIM", reason: "It can’t be opened.")]
    for one in worse + [failed, unsure, closed] {
      #expect(!one.isSafeToEject && !one.headline(card: "NIKON").localizedCaseInsensitiveContains("safe"))
      #expect(one.details.contains { $0.contains("NOT backed up") })
    }
  }
}
