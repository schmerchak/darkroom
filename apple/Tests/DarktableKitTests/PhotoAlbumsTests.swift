import CDTEngine
import Foundation
import Synchronization
import Testing
@testable import DarktableKit

@MainActor struct AlbumNameTests {
  @Test func aNameIsOneLineOfText() {
    #expect(PhotoAlbum.clean("  Trip\nto\u{0}Rome ") == "Trip to Rome")
    #expect(PhotoAlbum.clean(" \n") == "" && PhotoAlbum.clean(String(repeating: "é", count: 900)).count == 200)
  }

  @Test func aNewOneIsNumbered() {
    func album(_ name: String) -> PhotoAlbum { PhotoAlbum(id: 1, name: name, count: 0) }
    #expect(PhotoAlbum.newName(beside: [album("Trip")]) == "Untitled Album")
    #expect(PhotoAlbum.newName(beside: [album("Untitled Album"), album("Untitled Album 2")]) == "Untitled Album 3")
  }

  @Test func whatTheMenuSays() {
    #expect(PhotoAlbums.newTitle(1) == "New Album" && PhotoAlbums.newTitle(12) == "New Album with 12 Photos")
    #expect(PhotoAlbums.removeTitle(1) == "Remove from Album" && PhotoAlbums.removeTitle(3) == "Remove 3 Photos from Album")
  }
}

/// in the engine's library, which other suites use too: names of its own, and
/// no other album is looked at
@Suite(.serialized) @MainActor
struct PhotoAlbumsTests {
  let files = PhotoTrashTests(), undo = UndoManager(), store = AlbumStore()
  let tag = String(UUID().uuidString.prefix(8))

  init() { undo.groupsByEvent = false }

  func name(_ name: String) -> String { "\(name) \(tag)" }
  func albums() async -> [String: [Int]] {
    var all: [String: [Int]] = [:]
    for album in await PhotoLibrary.albums() where album.name.hasSuffix(tag) {
      let photos = await PhotoLibrary.photos(in: .album(album.id)).map(\.id)
      #expect(photos.count == album.count)
      all[String(album.name.dropLast(tag.count + 1))] = photos.sorted()
    }
    return all
  }
  func album(_ short: String) async throws -> PhotoAlbum { try #require(await PhotoLibrary.albums().first { $0.name == name(short) }) }
  func sidecar(_ file: String) -> String { (try? String(contentsOf: files.folder.appending(path: file + ".xmp"), encoding: .utf8)) ?? "" }
  func model(_ store: AlbumStore? = nil) -> PhotoAlbums {
    let m = PhotoAlbums(store: store ?? self.store, patience: .seconds(60))
    m.undoManager = undo
    return m
  }

  @Test func theLibraryAndTheSidecars() async throws {
    let a = try files.shot("A.jpg"), b = try files.shot("B.jpg")
    // both signs a tag cannot have
    let paris = "Paris, 2024 | days"
    let id = try store.make(name(paris), nil, [a])
    let empty = try store.make(name("Empty"), nil, [])
    #expect(id != empty && store.writeSidecar(a))
    #expect(await albums() == [paris: [a], "Empty": []])
    #expect(sidecar("A.jpg").contains("darktable|album|Paris\u{201a} 2024 \u{2223} days \(tag)"))
    // twice does nothing, nor does a photo that is not there
    #expect(try store.change(id, [a, b, 999_999], true) == [b])
    #expect(try store.change(id, [a, b], true) == [])
    #expect(store.writeSidecar(b) && sidecar("B.jpg").contains("darktable|album|Paris"))
    #expect(throws: AlbumProblem.taken) { try store.make(name("Empty"), nil, []) }
    #expect(throws: AlbumProblem.taken) { try store.rename(id, name("Empty")) }
    #expect(try store.rename(id, name("Rome")) == [a, b])
    #expect(await albums() == ["Rome": [a, b], "Empty": []])
    #expect(store.writeSidecar(a) && sidecar("A.jpg").contains("|Rome \(tag)") && !sidecar("A.jpg").contains("Paris"))
    #expect(try store.delete(id) == [a, b])
    #expect(store.writeSidecar(a) && !sidecar("A.jpg").contains("album"))
    #expect(await albums() == ["Empty": []])
    #expect(throws: AlbumProblem.gone) { try store.change(id, [a], true) }
    // a keyword's number is no album
    #expect(throws: AlbumProblem.gone) { try store.delete(1) }
    #expect(PhotoMarks.read(image: a) == PhotoMarks())
  }

  @Test func aLibraryThatCannotBeWrittenKeepsItsAlbums() async throws {
    let a = try files.shot("A.jpg"), b = try files.shot("B.jpg")
    let id = try store.make(name("Trip"), nil, [a])
    #expect(store.writeSidecar(a))
    let before = (files.rows(b), sidecar("A.jpg"))
    dte_test_fail_commits(1)
    #expect(throws: AlbumProblem.notWritten) { try store.make(name("Other"), nil, [a]) }
    #expect(throws: AlbumProblem.notWritten) { try store.rename(id, name("Other")) }
    #expect(throws: AlbumProblem.notWritten) { try store.delete(id) }
    #expect(throws: AlbumProblem.notWritten) { try store.change(id, [b], true) }
    #expect(throws: AlbumProblem.notWritten) { try store.change(id, [a], false) }
    dte_test_fail_commits(0)
    #expect(await albums() == ["Trip": [a]])
    #expect(files.rows(b) == before.0 && sidecar("A.jpg") == before.1)
  }

  // killed before the sidecars: the library has the new name, and opened by its
  // path the photo does not take the old one back
  @Test func sidecarsLeftBehindTakeNothingBack() async throws {
    let url = files.folder.appending(path: "A.jpg"), a = try files.shot("A.jpg")
    let id = try store.make(name("Trip"), nil, [a])
    #expect(store.writeSidecar(a))
    _ = try store.rename(id, name("Journey"))
    #expect(sidecar("A.jpg").contains("Trip"))
    _ = try #require(Fixture.engine.open(path: url.path))
    #expect(await albums() == ["Journey": [a]])
    #expect(store.writeSidecar(a) && sidecar("A.jpg").contains("Journey"))
  }

  @Test func fromAnotherComputer() async throws {
    let a = try files.shot("A.jpg")
    let id = try store.make(name("Trip"), nil, [a])
    #expect(store.writeSidecar(a))
    _ = try files.out(a)
    _ = try store.delete(id)
    let url = files.folder.appending(path: "A.jpg")
    for name in ["A.jpg", "A.jpg.xmp"] {
      try FileManager.default.moveItem(at: files.bin.appending(path: name), to: files.folder.appending(path: name))
    }
    let again = try files.add(url)
    #expect(await albums() == ["Trip": [again]])
    // no keyword: neither in Info nor in an exported file
    let session = try #require(Fixture.engine.open(photo: again))
    #expect(session.write(.tag("beach \(tag)", attached: true)))
    #expect(session.photoInfo(path: url.path).tags == ["beach \(tag)"])
    var settings = ExportSettings()
    settings.includeMetadata = true
    settings.folder = emptyFolder("exported").path
    let file = try #require(Fixture.engine.export(settings, paths: [url.path])?.run().files.first)
    let text = String(decoding: try Data(contentsOf: URL(filePath: file)), as: UTF8.self)
    #expect(text.contains("beach \(tag)") && !text.contains("Trip \(tag)") && !text.contains("darktable|album"))
  }

  // MARK: with the Trash

  @Test func aNumberGivenAgainIsNotTheAlbumOfAPhotoInTheTrash() async throws {
    let a = try files.shot("A.jpg")
    let first = try store.make(name("A"), nil, [a])
    #expect(store.writeSidecar(a))
    let removed = try files.out(a)
    _ = try store.delete(first)
    // the engine gives the number to no other album; forced here
    let second = try store.make(name("B"), nil, [])
    #expect(second != first)
    #expect(dte_library_exec("INSERT INTO data.tags (id, name) VALUES (\(first), 'darktable|album|\(name("C"))')") == 0)
    #expect(try PhotoRemoval.putBack(removed) == nil)
    #expect(await albums() == ["B": [], "C": []])
    #expect(!sidecar("A.jpg").contains("album"))
  }

  @Test func aPhotoComesBackToItsAlbum() async throws {
    let a = try files.shot("A.jpg")
    let first = try store.make(name("A"), nil, [a])
    #expect(store.writeSidecar(a))
    // renamed meanwhile
    var removed = try files.out(a)
    _ = try store.rename(first, name("B"))
    #expect(try PhotoRemoval.putBack(removed) == nil)
    #expect(await albums() == ["B": [a]])
    #expect(sidecar("A.jpg").contains("|B \(tag)"))
    // deleted and undone, with another number
    removed = try files.out(a)
    _ = try store.delete(first)
    #expect(dte_library_exec("INSERT INTO data.tags (id, name) VALUES (\(first), 'keyword \(tag)')") == 0)
    #expect(try store.make(name("B"), first, []) != first)
    #expect(files.rows(a).isEmpty)
    #expect(try PhotoRemoval.putBack(removed) == nil)
    #expect(await albums() == ["B": [a]])
  }

  // MARK: undo

  @Test func eachIsAStep() async throws {
    let a = try files.shot("A.jpg"), b = try files.shot("B.jpg"), c = try files.shot("C.jpg"), m = model()
    m.make(name("Trip"), with: [a, b])
    m.make("  ", with: [a])
    await m.finished()
    #expect(undo.undoActionName == "New Album")
    m.add([b, c], to: try await album("Trip"))
    m.add([b, c], to: try await album("Trip"))
    await m.finished()
    #expect(undo.undoActionName == "Add to Album (2 Photos)")
    m.rename(try await album("Trip"), to: name("Rome"))
    await m.finished()
    m.remove([a], from: try await album("Rome"))
    await m.finished()
    m.delete(try await album("Rome"))
    await m.finished()
    var states: [[String: [Int]]] = [await albums()]
    for _ in 0..<5 {
      undo.undo()
      await m.finished()
      states.append(await albums())
    }
    let all = [[:], ["Rome": [b, c]], ["Rome": [a, b, c]], ["Trip": [a, b, c]], ["Trip": [a, b]], [:]]
    #expect(states == all && !undo.canUndo)
    #expect(["A", "B", "C"].allSatisfy { !sidecar("\($0).jpg").contains("album") })
    // at once, without waiting
    for _ in 0..<4 { undo.redo() }
    await m.finished()
    #expect(await albums() == all[1] && m.trouble == nil)
    #expect(!sidecar("A.jpg").contains("album") && sidecar("C.jpg").contains("Rome"))
    for _ in 0..<4 { undo.undo() }
    await m.finished()
    #expect(await albums() == all[5])
  }

  @Test func amongMarksAndTheTrash() async throws {
    let a = try files.shot("A.jpg"), b = try files.shot("B.jpg"), m = model()
    let marks = CurrentMarks(), removing = PhotoRemoving(trash: files.trash)
    (marks.undoManager, removing.undoManager) = (undo, undo)
    marks.goTo = { marks.show($0, expected: PhotoMarks()) }
    func settle() async {
      await marks.settle()
      await removing.finished()
      await m.finished()
    }
    m.make(name("Trip"), with: [a, b])
    await settle()
    marks.show(a, expected: PhotoMarks())
    marks.rate(4)
    await settle()
    removing.remove([a], .trash, names: [:])
    await settle()
    #expect(await albums() == ["Trip": [b]])
    m.delete(try await album("Trip"))
    m.make(name("Other"), with: [b])
    await settle()
    #expect(await albums() == ["Other": [b]])
    for _ in 0..<3 {
      undo.undo()
      await settle()
    }
    #expect(await albums() == ["Trip": [a, b]])
    #expect(PhotoMarks.read(image: a)?.stars == 4)
    undo.undo()
    undo.undo()
    await settle()
    #expect(await albums() == [:] && PhotoMarks.read(image: a)?.stars == 0)
    for _ in 0..<5 {
      undo.redo()
      await settle()
    }
    #expect(await albums() == ["Other": [b]])
  }

  /// its sidecar is written again, or it would have the old name until the
  /// photo's next change
  @Test func aChangeWhileTheSidecarIsWrittenIsWrittenToo() async throws {
    let a = try files.shot("A.jpg"), wrote = Mutex(0), goesOn = DispatchSemaphore(value: 0), real = store
    var slow = store
    slow.writeSidecar = { photo in
      let isWritten = real.writeSidecar(photo)
      if wrote.withLock({ $0 += 1; return $0 }) == 1 { goesOn.wait() }
      return isWritten
    }
    let m = model(slow)
    var changes = 0
    m.onChange = { _, _, _ in changes += 1 }
    m.make(name("Trip"), with: [a])
    while wrote.withLock({ $0 }) == 0 || changes < 1 { try await Task.sleep(for: .milliseconds(5)) }
    m.rename(try await album("Trip"), to: name("Rome"))
    while changes < 2 { try await Task.sleep(for: .milliseconds(5)) }
    goesOn.signal()
    await m.finished()
    #expect(sidecar("A.jpg").contains("Rome") && !sidecar("A.jpg").contains("Trip"))
  }

  @Test func aSidecarThatCouldNotBeWrittenIsTriedAgain() async throws {
    let a = try files.shot("A.jpg"), b = try files.shot("B.jpg"), fails = Mutex(1), real = store
    var flaky = store
    flaky.writeSidecar = { photo in
      if photo == a, fails.withLock({ $0 -= 1; return $0 >= 0 }) { return false }
      return real.writeSidecar(photo)
    }
    let m = model(flaky)
    m.make(name("Trip"), with: [a, b])
    await m.finished()
    #expect(m.trouble == nil && m.unsaved.isEmpty && sidecar("A.jpg").contains("Trip") && sidecar("B.jpg").contains("Trip"))
    // for longer than it is tried: the user can ask for it
    fails.withLock { $0 = 3 }
    m.rename(try await album("Trip"), to: name("Rome"))
    await m.finished()
    #expect(m.trouble != nil && m.unsaved == [a] && !sidecar("A.jpg").contains("Rome") && sidecar("B.jpg").contains("Rome"))
    m.saveAgain()
    await m.finished()
    #expect(m.trouble == nil && m.unsaved.isEmpty && sidecar("A.jpg").contains("Rome"))
  }

  @Test func whatFailedIsToldAndNoStep() async throws {
    let a = try files.shot("A.jpg")
    final class Bad: Sendable { let isBad = Mutex(true) }
    let bad = Bad(), real = store
    var broken = store
    broken.change = { album, photos, isIn throws(AlbumProblem) in
      if bad.isBad.withLock({ $0 }) { throw .notWritten }
      return try real.change(album, photos, isIn)
    }
    broken.writeSidecar = { _ in false }
    let m = model(broken)
    _ = try store.make(name("Trip"), nil, [a])
    var told: [[Int]] = [], left: [[Int]] = []
    m.onLeaving = { photos, _ in left.append(photos); return true }
    m.onChange = { photos, isLeft, isBack in if isLeft, isBack { told.append(photos) } }
    m.remove([a], from: try await album("Trip"))
    #expect(left == [[a]])
    await m.finished()
    #expect(m.trouble == "Nothing was removed from “\(name("Trip"))”. The library could not be written.")
    #expect(told == [[a]] && !undo.canUndo)
    #expect(await albums() == ["Trip": [a]])
    m.rename(try await album("Trip"), to: name("Rome"))
    await m.finished()
    #expect(m.trouble == "The library has the change, but the sidecar files of 1 photo could not be written.")
    // one whose undo failed is undone by the next
    bad.isBad.withLock { $0 = false }
    m.remove([a], from: try await album("Rome"))
    await m.finished()
    bad.isBad.withLock { $0 = true }
    undo.undo()
    await m.finished()
    bad.isBad.withLock { $0 = false }
    undo.redo()
    undo.undo()
    await m.finished()
    #expect(await albums() == ["Rome": [a]])
  }
}
