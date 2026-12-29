import CDTEngine
import Foundation
import Testing
@testable import DarktableKit

struct FolderKeysTests {
  let root = emptyFolder("Añadir")

  @Test func wholeNamesCount() {
    #expect(FolderKeys.isWithin("/a/b", "/a/b") && FolderKeys.isWithin("/a/b/c", "/a/b") && FolderKeys.isWithin("/a", "/"))
    #expect(!FolderKeys.isWithin("/a/bc", "/a/b") && !FolderKeys.isWithin("/a", "/a/b"))
  }

  @Test func oneFolderByManyWays() throws {
    let folder = root.appending(path: "Sub/Été")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: root.appending(path: "way"), withDestinationURL: root.appending(path: "Sub"))
    let keys = FolderKeys(), key = keys.key(folder.path)
    var ways = [root.path + "/way/Été", folder.path.decomposedStringWithCanonicalMapping, folder.path.precomposedStringWithCanonicalMapping, folder.path + "/"]
    // the scratch folder is /private/var, and /var
    if folder.path.hasPrefix("/private/") { ways.append(String(folder.path.dropFirst(8))) }
    let isCased = pathconf(folder.path, _PC_CASE_SENSITIVE) == 1
    for way in ways { #expect(keys.key(way) == key, "\(way)") }
    #expect((keys.key(folder.path.uppercased()) == key) == !isCased)
    // the same of one that is not there
    #expect(keys.key(root.path + "/way/gone/b") == keys.key(root.path + "/Sub/gone/b"))
    #expect((keys.key(root.path + "/Sub/GONE") == keys.key(root.path + "/Sub/gone")) == !isCased)
    #expect(keys.key(ofFile: root.path + "/way/a.jpg") == keys.key(root.path + "/Sub") + "/a.jpg")
    #expect(keys.key("/") == "/" && keys.key(ofFile: "/a.jpg").hasSuffix("/a.jpg"))
  }
}

struct SavedFoldersTests {
  let root = emptyFolder()

  func library(_ paths: String...) -> [LibraryFolder] { paths.enumerated().map { LibraryFolder(id: $0 + 1, path: $1, count: 10) } }
  func make(_ path: String) -> URL {
    let url = root.appending(path: path)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  @Test func theFirstListIsTheTopmost() {
    #expect(SavedFolders.topmost(["/none/a/b", "/none/a", "/none/ab", "/none/a/b/c", "/none/d/e", "/none/A"]).count == 3)
    let saved = SavedFolders(in: root)
    let rows = saved.rows(of: library("/none/a/b", "/none/a", "/none/ab", "/none/d/e"))
    #expect(rows.map(\.path) == ["/none/a", "/none/ab", "/none/d/e"] && rows.map(\.count) == [20, 10, 10] && rows[0].folders == [1, 2])
    // what was in them before is not wanted
    #expect(saved.change { $0.places.map(\.unseen) } == [["/none/a"], ["/none/ab"], ["/none/d/e"]])
    // it is made once: a photo opened later adds none
    let next = SavedFolders(in: root)
    #expect(next.rows(of: library("/none/a", "/none/x")).map(\.path) == ["/none/a", "/none/ab", "/none/d/e"])
  }

  @Test func anEmptyLibraryStartsWithNone() {
    #expect(SavedFolders(in: root).rows(of: []).isEmpty)
    #expect(SavedFolders(in: root).rows(of: library("/none/a")).isEmpty)
  }

  // the first list again: nothing in it is wanted without being asked for
  @Test func aFileThatCannotBeRead() throws {
    makeFile(root.appending(path: "folders.json"), "{ half")
    let saved = SavedFolders(in: root)
    #expect(saved.rows(of: library("/none/a")).map(\.path) == ["/none/a"])
    #expect(saved.change { $0.places[0] } == .init(path: "/none/a", isByHand: false, unseen: ["/none/a"]))
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
  }

  // a test copy had "photos" twice, by /tmp and by /private/tmp
  @Test func twoSpellingsAreOneRow() throws {
    let photos = make("photos")
    try FileManager.default.createSymbolicLink(at: root.appending(path: "way"), withDestinationURL: root)
    let way = root.path + "/way/photos"
    let saved = SavedFolders(in: root), rows = saved.rows(of: library(photos.path, way))
    #expect(rows.count == 1 && rows[0].count == 20 && rows[0].folders == [1, 2])
    #expect(saved.take([URL(filePath: way)]).map(\.path) == [rows[0].path])
    #expect(saved.rows(of: library(photos.path, way)).count == 1)
  }

  @Test func aFolderInAnotherHasItsOwnRow() {
    let outer = make("a"), inner = make("a/b"), saved = SavedFolders(in: root)
    _ = saved.take([outer])
    _ = saved.take([inner, inner])
    let rows = saved.rows(of: library(outer.path, inner.path, inner.path + "c"))
    #expect(rows.map(\.name) == ["a", "b"] && rows.map(\.count) == [30, 10])
  }

  @Test func filesAndPackagesHaveNone() {
    let saved = SavedFolders(in: root), file = makeFile(root.appending(path: "a.jpg"))
    #expect(saved.take([file, make("My.photoslibrary")]).count == 2)
    #expect(saved.rows(of: []).isEmpty)
  }

  @Test func addingByHandAsksForAllInIt() {
    let old = make("old"), new = make("old/new"), saved = SavedFolders(in: root)
    _ = saved.rows(of: library(old.path))
    saved.change { $0.places[0].unseen = [old.path, new.path + "/deep"] }
    _ = saved.take([new])
    #expect(saved.change { $0.places.first { $0.path == old.path } }?.unseen == [old.path])
    // stopped, the rest is not wanted
    saved.leaveRest(of: [new])
    #expect(saved.change { $0.places.first { $0.path == new.path } }?.unseen == [new.path])
    _ = saved.take([old])
    #expect(saved.change { $0.places.map(\.unseen) } == [[], []])
  }

  @MainActor @Test func removingARowCanBeUndone() async {
    let saved = SavedFolders(in: root), undo = UndoManager()
    undo.groupsByEvent = false
    _ = saved.rows(of: library("/none/a", "/none/b"))
    let was = saved.change { $0 }
    let rows = FolderRows(saved)
    rows.undoManager = undo
    var changes = 0
    rows.onChange = { changes += 1 }
    rows.remove("/none/a")
    await rows.finished()
    #expect(saved.change { $0.places.map(\.path) } == ["/none/b"] && changes == 1 && undo.undoActionName == "Remove from Sidebar")
    #expect(SavedFolders(in: root).rows(of: []).map(\.path) == ["/none/b"])
    undo.undo()
    await rows.finished()
    #expect(Set(saved.change { $0.places.map(\.path) }) == Set(was.places.map(\.path)) && saved.change { $0.places.allSatisfy { $0.unseen == [$0.path] } })
    undo.redo()
    await rows.finished()
    #expect(saved.change { $0.places.map(\.path) } == ["/none/b"] && changes == 3)
  }
}

/// in darktable's library
@Suite(.serialized) @MainActor struct SpellingTests {
  let root = emptyFolder("spelling")
  init() { _ = Fixture.engine }

  func raw(_ name: String) throws -> String {
    let to = root.appending(path: name)
    try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(atPath: Fixture.raw, toPath: to.path)
    return to.path
  }

  // as one that was opened by another way than its folder was added
  @Test func aFolderUnderTwoSpellings() async throws {
    let a = try raw("Fotos/Año.cr2"), b = try raw("Fotos/b.cr2")
    try FileManager.default.createSymbolicLink(at: root.appending(path: "way"), withDestinationURL: root.appending(path: "Fotos"))
    let one = try #require(Fixture.engine.open(path: a)).libraryID
    let two = try #require(Fixture.engine.open(path: root.path + "/way/b.cr2")).libraryID
    let mine = await PhotoLibrary.folders().filter { $0.path.hasPrefix(root.path) }
    #expect(mine.count == 2)
    for path in [root.path + "/Fotos", root.path + "/way"] {
      #expect(Set(await PhotoLibrary.photos(in: .folder(path)).map(\.id)) == [one, two])
      for file in ["Año.cr2", "b.cr2"] {
        guard case .known(let photo, _) = PhotoLibrary.add(path + "/" + file) else { Issue.record("\(file) was added again"); continue }
        #expect(photo == (file == "b.cr2" ? two : one))
      }
    }
    #expect(await PhotoLibrary.folders().filter { $0.path.hasPrefix(root.path) } == mine)
    _ = b
  }

  // the library has a name as it was spelled once
  @Test(arguments: ["P.CR2", "AÑO.cr2", "nfd"]) func aFileUnderAnotherSpelling(_ name: String) async throws {
    let path = try raw(name == "nfd" ? "año.cr2".precomposedStringWithCanonicalMapping : name.lowercased())
    guard case .added(let photo, _) = PhotoLibrary.add(path) else { Issue.record("not added"); return }
    let other = name == "nfd" ? "año.cr2".decomposedStringWithCanonicalMapping : name
    #expect(dte_library_exec("UPDATE main.images SET filename = '\(other)' WHERE id = \(photo)") == 0)
    guard pathconf(root.path, _PC_CASE_SENSITIVE) != 1 else { return }
    #expect(PhotoLibrary.add(path) == .known(photo: photo, folder: try #require(await PhotoLibrary.photos(in: .folder(root.path)).first).folder))
  }
}
