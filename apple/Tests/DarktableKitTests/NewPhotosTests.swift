import Foundation
import Synchronization
import Testing
@testable import DarktableKit

/// a library of paths, for what is added to it
private final class Shelf: Sendable {
  let paths = Mutex<[String]>([])
  /// files no program can read
  let bad = Mutex<Set<String>>([])
  let tries = Mutex<[String]>([])

  let reads = Mutex(0)

  @Sendable func photos() -> [PhotoFile] {
    reads.withLock { $0 += 1 }
    return paths.withLock { $0 }.enumerated().map { PhotoFile(photo: $0 + 1, path: $1) }
  }
  @Sendable func add(_ path: String) -> AddOutcome {
    tries.withLock { $0.append(path) }
    if bad.withLock({ $0.contains(path) }) { return .failed("It can’t be read as a photo.") }
    return paths.withLock {
      if let i = $0.firstIndex(of: path) { return .known(photo: i + 1, folder: 1) }
      $0.append(path)
      return .added(photo: $0.count, folder: 1)
    }
  }
}

@MainActor struct NewPhotosTests {
  let root = emptyFolder("new"), home = emptyFolder("home")
  private let shelf = Shelf()

  init() { makeFile(home.appending(path: "folders.json"), #"{"places":[]}"#) }

  private func saved() -> SavedFolders { SavedFolders(in: home) }
  /// the list as it begins in a library from before there was one
  private func old(_ folders: String...) -> SavedFolders {
    try? FileManager.default.removeItem(at: home.appending(path: "folders.json"))
    let saved = saved()
    _ = saved.rows(of: folders.enumerated().map { LibraryFolder(id: $0 + 1, path: at($1), count: 1) })
    return saved
  }
  private nonisolated func at(_ path: String) -> String { root.path + "/" + path }
  @discardableResult private nonisolated func file(_ path: String, _ text: String = "x") -> String { makeFile(root.appending(path: path), text).path }
  private func names() -> [String] { shelf.paths.withLock { $0 }.map { String($0.dropFirst(root.path.count + 1)) }.sorted() }
  private func looker(_ saved: SavedFolders, guarded: GuardedFolders = GuardedFolders(home: "/none", identity: "me")) -> NewPhotos {
    NewPhotos(saved, guarded: guarded, settle: .milliseconds(30), photos: shelf.photos, add: shelf.add)
  }
  private func look(_ saved: SavedFolders, in path: String? = nil, asks: Bool = false, guarded: GuardedFolders? = nil) async -> [AddReport] {
    let new = guarded.map { looker(saved, guarded: $0) } ?? looker(saved)
    var reports: [AddReport] = []
    new.onFinished = { reports.append($0) }
    new.look(in: path, asks: asks)
    await new.finished()
    return reports
  }

  // what lies in a folder of an old library was never asked for
  @Test func theFirstLookAddsNothing() async {
    shelf.paths.withLock { $0 = [file("a/known.jpg")] }
    file("a/old.jpg"); file("a/sub/old.jpg")
    let saved = old("a")
    #expect(await look(saved).isEmpty && names() == ["a/known.jpg"])
    file("a/new.jpg"); file("a/sub/new.jpg"); file("a/fresh/new.jpg"); file("b/new.jpg")
    shelf.reads.withLock { $0 = 0 }
    let reports = await look(saved)
    #expect(shelf.reads.withLock { $0 } == 1)
    #expect(names() == ["a/fresh/new.jpg", "a/known.jpg", "a/new.jpg", "a/sub/new.jpg"])
    #expect(reports.map(\.added.count) == [3] && reports[0].wasFound && reports[0].failures.isEmpty)
    // and after a launch
    #expect(await look(self.saved()).isEmpty && names().count == 4)
  }

  @Test func aFirstLookThatIsCutShortIsDoneOver() async {
    for i in 0..<300 { file("a/\(i)/old.jpg") }
    let saved = old("a"), new = looker(saved)
    new.look()
    new.stop()
    await new.finished()
    // killed in the middle of a write, the file is as it was
    #expect(await look(self.saved()).isEmpty && names().isEmpty)
    file("a/new.jpg")
    #expect(await look(self.saved()).count == 1 && names() == ["a/new.jpg"])
  }

  @Test func aFolderThatIsAwayHasItsFirstLookLater() async throws {
    let saved = old("disk/a")
    #expect(await look(saved).isEmpty)
    file("disk/a/old.jpg")
    #expect(await look(saved).isEmpty && names().isEmpty)
    file("disk/a/new.jpg")
    #expect(await look(saved).count == 1 && names() == ["disk/a/new.jpg"])
  }

  @Test func aFolderThatCannotBeOpenedHasItsFirstLookLater() async throws {
    file("a/closed/old.jpg")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: at("a/closed"))
    let saved = old("a")
    #expect(await look(saved).isEmpty)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: at("a/closed"))
    file("a/new.jpg")
    #expect(await look(saved).count == 1 && names() == ["a/new.jpg"])
  }

  @Test func aFolderAddedByHandGivesAll() async {
    file("a/one.jpg"); file("a/b/two.jpg"); file("a/c/old.jpg"); file("ab/no.jpg")
    let saved = saved()
    _ = saved.take([URL(filePath: at("a/b"))])
    #expect(await look(saved).count == 1 && names() == ["a/b/two.jpg"])
    // one in a folder that was there before: only it
    let next = old("a")
    _ = next.take([URL(filePath: at("a/b"))])
    file("a/b/three.jpg")
    #expect(await look(next).count == 1 && names() == ["a/b/three.jpg", "a/b/two.jpg"])
    // now all of it is asked for
    _ = next.take([URL(filePath: at("a"))])
    #expect(await look(next).count == 1 && names() == ["a/b/three.jpg", "a/b/two.jpg", "a/c/old.jpg", "a/one.jpg"])
  }

  @Test func whatIsLeftAfterACancelStaysOut() async {
    file("a/one.jpg")
    let saved = saved(), a = URL(filePath: at("a"))
    _ = saved.take([a])
    saved.leaveRest(of: [a])
    #expect(await look(saved).isEmpty)
    file("a/two.jpg")
    #expect(await look(saved).count == 1 && names() == ["a/two.jpg"])
  }

  @Test func removedPhotosStayOut() async {
    let saved = saved(), a = file("a/one.jpg"), b = file("a/two.jpg")
    // before its folder is in the list
    saved.leaveOut([a], trashed: false)
    file("list/x.jpg")
    _ = saved.take([URL(filePath: at("list"))])
    #expect(saved.change { $0.notes.count } == 1)
    saved.change { $0.places.append(.init(path: at("a"), isByHand: true, unseen: [])) }
    saved.leaveOut([b], trashed: true)
    #expect(await look(saved).count == 1 && names() == ["list/x.jpg"])
    // changed by another program
    file("a/one.jpg", "changed")
    // another photo in the place of one in the Trash
    file("a/two.jpg", "another")
    #expect(await look(self.saved()).count == 1 && names() == ["a/two.jpg", "list/x.jpg"])
    // undone, the library has it: its note goes
    saved.forget([a])
    shelf.paths.withLock { $0.append(a) }
    #expect(await look(saved).isEmpty && saved.change { $0.notes[a] } == nil)
  }

  @Test func aRemovedPhotoIsAddedByHand() async {
    let a = file("a/one.jpg"), saved = saved()
    _ = saved.take([URL(filePath: at("a"))])
    saved.leaveOut([a], trashed: false)
    #expect(await look(saved).isEmpty)
    _ = saved.take([URL(filePath: at("a"))])
    #expect(await look(saved).count == 1 && names() == ["a/one.jpg"])
  }

  @Test func aPhotoThatStaysOutCanBeMoved() async throws {
    let a = file("a/one.jpg"), saved = saved()
    _ = saved.take([URL(filePath: at("a"))])
    saved.leaveOut([a], trashed: false)
    try FileManager.default.createDirectory(atPath: at("a/b"), withIntermediateDirectories: true)
    try FileManager.default.moveItem(atPath: a, toPath: at("a/b/one.jpg"))
    #expect(await look(saved).isEmpty)
    #expect(await look(saved).isEmpty && saved.change { $0.notes.keys.first } == at("a/b/one.jpg"))
  }

  @Test func exportsDoNotComeBack() async {
    let saved = saved()
    file("a/one.jpg")
    _ = saved.take([URL(filePath: at("a"))])
    _ = await look(saved)
    let made = Made { [self] in
      let path = file("a/out/one.jpg")
      // a look in the middle of it
      let look = FolderLook(in: [.init(path: at("a"), asks: false)], keys: FolderKeys(), guarded: GuardedFolders(home: "/none", identity: ""),
                            allowed: [:], own: home.path) { false }!
      #expect(saved.judge(look, known: [], keys: FolderKeys(), identity: "").map(\.path) == [at("a/one.jpg")])
      return [path]
    }
    _ = await Task.detached { [root] in NotedExport(made, to: root.path + "/a/out", saved).run() }.value
    #expect(await look(saved).isEmpty && names() == ["a/one.jpg"])
    #expect(saved.change { $0.writing.isEmpty && $0.notes.count == 1 })
    file("a/out/two.jpg")
    #expect(await look(self.saved()).count == 1 && names() == ["a/one.jpg", "a/out/two.jpg"])
  }

  // killed, nothing but the start is known
  @Test func anExportThatWasKilledDoesNotComeBack() async throws {
    let before = saved()
    file("a/earlier.jpg")
    _ = before.take([URL(filePath: at("a"))])
    try await Task.sleep(for: .seconds(2.2))
    _ = before.startWriting(at("a"))
    file("a/made.jpg")
    let after = saved()
    #expect(await look(after).count == 1 && names() == ["a/earlier.jpg"])
    #expect(after.change { $0.writing.isEmpty })
    file("a/new.jpg")
    #expect(await look(after).count == 1 && names() == ["a/earlier.jpg", "a/new.jpg"])
  }

  @Test func aFileStillBeingWrittenWaits() async throws {
    let saved = saved(), path = file("a/big.jpg"), new = looker(saved)
    file("a/empty.jpg", "")
    _ = saved.take([URL(filePath: at("a"))])
    var sizes: [Int] = []
    new.onAdded = { _ in sizes.append((try? Data(contentsOf: URL(filePath: path)).count) ?? 0) }
    let writer = Task.detached {
      let handle = try FileHandle(forWritingTo: URL(filePath: path))
      for _ in 0..<40 {
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(count: 1000))
        try await Task.sleep(for: .milliseconds(10))
      }
    }
    try await Task.sleep(for: .milliseconds(30))
    new.look()
    await new.finished()
    try await writer.value
    #expect(sizes == [40001] && names() == ["a/big.jpg"])
  }

  @Test func aFileThatCannotBeReadIsTriedOnce() async {
    let saved = saved(), path = file("a/bad.jpg")
    shelf.bad.withLock { _ = $0.insert(path) }
    _ = saved.take([URL(filePath: at("a"))])
    for _ in 0..<3 { #expect(await look(saved).isEmpty) }
    #expect(shelf.tries.withLock(\.count) == 1)
    file("a/bad.jpg", "whole")
    shelf.bad.withLock { $0 = [] }
    #expect(await look(saved).count == 1 && names() == ["a/bad.jpg"])
  }

  @Test func twoWaysAreOneFile() async throws {
    try FileManager.default.createSymbolicLink(atPath: at("way"), withDestinationPath: file("a/one.jpg").replacing("/one.jpg", with: ""))
    let saved = saved()
    shelf.paths.withLock { $0 = [at("way/one.jpg")] }
    saved.change { $0.places = [.init(path: at("way"), isByHand: true, unseen: []), .init(path: at("a"), isByHand: true, unseen: [])] }
    #expect(await look(saved).isEmpty)
    file("a/two.jpg")
    #expect(await look(saved).map(\.added.count) == [1])
    saved.leaveOut([at("way/three.jpg")], trashed: false)
    file("a/three.jpg")
    #expect(await look(saved).isEmpty)
  }

  // macOS would ask at a launch
  @Test func guardedFoldersWaitForTheUser() async {
    let guarded = GuardedFolders(home: root.path, identity: "me")
    #expect(guarded.root(of: at("Desktop/a")) == at("Desktop").lowercased() && guarded.root(of: at("Desktops")) == nil)
    #expect(guarded.root(of: "/Volumes/Disk/a/b") == "/volumes/disk" && guarded.root(of: "/Volumes") == nil)
    file("Desktop/a/old.jpg"); file("Desktop/c/x.jpg"); file("Pictures/old.jpg")
    let saved = old("Desktop/a", "Pictures"), row = at("Desktop/a")
    #expect(await look(saved, guarded: guarded).isEmpty)
    #expect(saved.change { $0.places.map(\.unseen) } == [[row], []])
    // chosen: its first look
    #expect(await look(saved, in: row, asks: true, guarded: guarded).isEmpty && saved.change { $0.places.allSatisfy(\.unseen.isEmpty) })
    file("Desktop/a/new.jpg")
    #expect(await look(saved, guarded: guarded).count == 1 && names() == ["Desktop/a/new.jpg"])
    // a build macOS has not heard of
    file("Desktop/a/newer.jpg")
    let other = GuardedFolders(home: root.path, identity: "other")
    #expect(await look(saved, guarded: other).isEmpty)
    _ = saved.take([URL(filePath: at("Desktop/c"))], guarded: other)
    #expect(await look(saved, guarded: other).count == 1 && names().count == 3)
  }

  // one folder above it: it is stepped over
  @Test func aGuardedFolderInAnother() async {
    file("Desktop/old.jpg"); file("one.jpg")
    let saved = saved()
    saved.change { $0.places = [.init(path: root.path, isByHand: false, unseen: [root.path])] }
    let guarded = GuardedFolders(home: root.path, identity: "me")
    #expect(await look(saved, guarded: guarded).isEmpty && saved.change { $0.places[0].unseen } == [at("Desktop")])
  }

  @Test func theUsersWorkGoesFirst() async {
    file("a/one.jpg"); file("a/two.jpg")
    let saved = saved(), new = looker(saved)
    _ = saved.take([URL(filePath: at("a"))])
    var held = 0
    new.hold = { [self] in
      held += 1
      // removed from the sidebar meanwhile
      await Task.detached { _ = saved.remove(root.path + "/a") }.value
    }
    new.look()
    await new.finished()
    #expect(held == 1 && names().isEmpty)
  }

  @Test func hiddenFilesAndPackagesAreLeftAlone() async {
    file("a/.hidden.jpg"); file("a/.sub/one.jpg"); file("a/My.photoslibrary/one.jpg"); file("a/notes.txt")
    let saved = saved()
    _ = saved.take([URL(filePath: at("a"))])
    #expect(await look(saved).isEmpty && shelf.tries.withLock(\.isEmpty))
  }

  // the list as the version before wrote it
  @Test func aListWithoutNotes() {
    makeFile(home.appending(path: "folders.json"), #"{"places":[{"path":"/none/a","isByHand":true,"unseen":[]}]}"#)
    #expect(saved().change { $0.places.map(\.path) } == ["/none/a"])
  }
}

private struct Made: ExportWork {
  let make: @Sendable () -> [String]
  var count: Int { 1 }
  var done: Int { 0 }
  var at: Int? { nil }
  func run(each: (Int, ExportResult.Image) -> Void) -> ExportResult {
    ExportResult(canceled: false, images: [.init(source: "a", status: .exported, files: make(), error: nil)])
  }
  func cancel() {}
}
