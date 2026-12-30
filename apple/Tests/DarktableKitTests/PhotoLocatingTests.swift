import CDTEngine
import Foundation
import Testing
@testable import DarktableKit

/// photos moved in the Finder, found again by the folder checks and by the user,
/// with the real library
@Suite(.serialized) @MainActor
struct PhotoLocatingTests {
  let root = URL(filePath: PhotoFiles.realPath(emptyFolder("locating").path)!), home = emptyFolder("home")
  let saved: SavedFolders

  init() {
    _ = Fixture.engine
    makeFile(home.appending(path: "folders.json"), #"{"places":[]}"#)
    saved = SavedFolders(in: home)
  }

  private func at(_ path: String) -> String { root.path + "/" + path }
  @discardableResult private func raw(_ path: String) throws -> String {
    let url = root.appending(path: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: Fixture.repo.appending(path: "src/tests/integration/images/mire1.cr2"), to: url)
    return url.path
  }
  /// no date in it
  @discardableResult private func scan(_ path: String) throws -> String { try makeFile(root.appending(path: path), "").path.also { try PhotoTrashTests.picture.write(to: URL(filePath: $0)) } }
  private func add(_ path: String, stars: Int = 4) throws -> Int {
    guard case .added(let photo, _) = PhotoLibrary.add(path) else { throw EngineError(description: "\(path) was not added") }
    #expect(PhotoMarks(stars: stars, flag: .none, labels: []).write(image: photo))
    return photo
  }
  private func move(_ from: String, _ to: String) throws {
    let to = root.appending(path: to)
    try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: root.appending(path: from), to: to)
  }
  private func here() -> [String: Int] {
    Dictionary(PhotoLibrary.files().filter { $0.path.hasPrefix(root.path + "/") }.map { (String($0.path.dropFirst(root.path.count + 1)), $0.photo) }) { a, _ in a }
  }
  private func stars(_ photo: Int) -> Int? { PhotoMarks.read(image: photo)?.stars }
  private func look() async -> (located: [RelocatedPhoto], added: Int) {
    // the other tests' are of the same picture
    let all = MissingPhotos.library(), own = root.path + "/"
    let missing = MissingPhotos(photos: { all.photos().filter { $0.path.hasPrefix(own) } }, isGone: all.isGone, isFile: all.isFile, locate: all.locate)
    let new = NewPhotos(saved, guarded: GuardedFolders(home: "/none", identity: "me"), settle: .milliseconds(20), known: PhotoLibrary.fileKeys,
                        add: PhotoLibrary.add, missing: missing)
    var located: [RelocatedPhoto] = [], added = 0
    new.onLocated = { located += $0 }
    new.onFinished = { added += $0.added.count }
    new.look()
    await new.finished()
    return (located, added)
  }
  private func locating() -> (PhotoLocating, UndoManager) {
    let locating = PhotoLocating(saved), undo = UndoManager()
    undo.groupsByEvent = false
    locating.undoManager = undo
    return (locating, undo)
  }

  // MARK: by itself

  @Test func aMovedPhotoIsFoundAndNotAddedAnew() async throws {
    _ = saved.take([root])
    let photo = try add(raw("a/1.cr2")), stays = try add(raw("a/2.cr2"))
    #expect(await look().located.isEmpty)
    try move("a/1.cr2", "b/c/1.cr2")
    let found = await look()
    #expect(found.located.map(\.now) == [photo] && found.added == 0)
    #expect(here() == ["b/c/1.cr2": photo, "a/2.cr2": stays] && stars(photo) == 4)
    #expect(await look().located.isEmpty)
  }

  // undone, it is another photo from now on
  @Test func undoneItStaysApart() async throws {
    _ = saved.take([root])
    let photo = try add(raw("a/1.cr2")), (locating, _) = locating()
    try move("a/1.cr2", "b/1.cr2")
    let step = locating.found(await look().located)
    locating.undo(step)
    await locating.finished()
    #expect(here() == ["a/1.cr2": photo] && step.isUndone)
    let next = await look()
    #expect(next.located.isEmpty && next.added == 1 && Set(here().keys) == ["a/1.cr2", "b/1.cr2"])
    // also after a launch
    #expect(SavedFolders(in: home).change { $0.apart.count } == 1)
    #expect(await look().located.isEmpty)
  }

  // a version before this one added the file again
  @Test func pairsOfBeforeBecomeOne() async throws {
    _ = saved.take([root])
    let photo = try add(raw("a/1.cr2"))
    try move("a/1.cr2", "b/1.cr2")
    let copy = try add(at("b/1.cr2"), stars: 0)
    let found = await look()
    #expect(found.located.map(\.now) == [photo] && found.located.first?.gone == [copy] && here() == ["b/1.cr2": photo])
  }

  @Test func whatIsNotCertainIsLeft() async throws {
    _ = saved.take([root])
    // two files that could be it
    let photo = try add(raw("a/1.cr2"))
    try move("a/1.cr2", "b/1.cr2")
    try raw("c/1.cr2")
    // another name, and one that tells no date
    let renamed = try add(raw("a/2.cr2")), plain = try add(scan("a/s.jpg"))
    try move("a/2.cr2", "a/two.cr2")
    try move("a/s.jpg", "b/s.jpg")
    // a copy: the first one is where it was
    let copied = try add(raw("a/3.cr2"))
    try raw("b/3.cr2")
    #expect(await look().located.isEmpty)
    let now = here()
    #expect(now["a/1.cr2"] == photo && now["a/2.cr2"] == renamed && now["a/s.jpg"] == plain && now["a/3.cr2"] == copied)
  }

  // an export has the photo's name and date, and what was taken out stays out
  @Test func exportsAndRemovedPhotosAreNotIt() async throws {
    _ = saved.take([root])
    let photo = try add(raw("a/1.cr2")), other = try add(raw("a/2.cr2"))
    try move("a/1.cr2", "out/1.cr2")
    try move("a/2.cr2", "out/2.cr2")
    let id = saved.startWriting(at("out"))
    saved.finishWriting(id, [at("out/1.cr2")])
    saved.leaveOut([at("out/2.cr2")], trashed: false)
    #expect(await look().located.isEmpty && here() == ["a/1.cr2": photo, "a/2.cr2": other])
  }

  @Test func anOpenPhotoIsNotTakenAway() async throws {
    _ = saved.take([root])
    let photo = try add(raw("a/1.cr2"))
    try move("a/1.cr2", "b/1.cr2")
    let copy = try add(at("b/1.cr2"), stars: 0)
    var session: EditSession? = try #require(Fixture.engine.open(photo: copy))
    #expect(await look().located.isEmpty && session != nil)
    session = nil
    #expect(await look().located.map(\.now) == [photo])
  }

  // MARK: by the user

  @Test func locatingOneFindsTheRestOfItsFolder() async throws {
    let one = try add(raw("a/1.cr2")), two = try add(raw("a/2.cr2")), deep = try add(raw("a/x/3.cr2")), gone = try add(raw("a/4.cr2"))
    try FileManager.default.removeItem(atPath: at("a/4.cr2"))
    try move("a", "b")
    let (locating, undo) = locating()
    var reports: [PhotoLocating.Report] = []
    locating.onFinished = { reports.append($0) }
    #expect(await PhotoLocating.doubt(one, URL(filePath: at("b/1.cr2"))) == nil)
    locating.locate(one, at: URL(filePath: at("b/1.cr2")))
    await locating.finished()
    let after = ["b/1.cr2": one, "b/2.cr2": two, "b/x/3.cr2": deep, "a/4.cr2": gone]
    #expect(here() == after)
    #expect(reports.map(\.summary) == ["“1.cr2” and 2 other photos were found. 1 from the same folder is still missing."])
    undo.undo()
    await locating.finished()
    #expect(here() == ["a/1.cr2": one, "a/2.cr2": two, "a/x/3.cr2": deep, "a/4.cr2": gone])
    undo.redo()
    await locating.finished()
    #expect(here() == after && saved.change { $0.apart.isEmpty })
    undo.undo()
    await locating.finished()
    #expect(here()["a/1.cr2"] == one)
  }

  @Test func aRenamedFolderKeepsItsRow() async throws {
    _ = saved.take([URL(filePath: try raw("a/x/1.cr2")).deletingLastPathComponent().deletingLastPathComponent()])
    let one = try add(at("a/x/1.cr2")), plain = try add(scan("a/s.jpg"))
    try move("a", "b")
    let (locating, undo) = locating()
    var reports: [PhotoLocating.Report] = []
    locating.onFinished = { reports.append($0) }
    locating.locate(folder: at("a"), at: URL(filePath: at("b")))
    await locating.finished()
    #expect(here() == ["b/x/1.cr2": one, "b/s.jpg": plain] && saved.change { $0.places.map(\.path) } == [at("b")])
    #expect(reports.map(\.summary) == ["2 photos were found."])
    // the folder's checks go on there
    try raw("b/new.cr2")
    #expect(await look().added == 1)
    undo.undo()
    await locating.finished()
    #expect(saved.change { $0.places.map(\.path) } == [at("a")] && here()["a/x/1.cr2"] == one)
  }

  @Test func aRowFollowsAlsoIfOnePhotoLiesElsewhereInIt() async throws {
    _ = saved.take([URL(filePath: try raw("a/x/1.cr2")).deletingLastPathComponent().deletingLastPathComponent()])
    let one = try add(at("a/x/1.cr2")), two = try add(raw("a/x/2.cr2"))
    try move("a", "b")
    try move("b/x/2.cr2", "b/y/2.cr2")
    let (locating, _) = locating()
    locating.locate(folder: at("a"), at: URL(filePath: at("b")))
    await locating.finished()
    #expect(here() == ["b/x/1.cr2": one, "b/y/2.cr2": two] && saved.change { $0.places.map(\.path) } == [at("b")])
  }

  // the JPEG tells no date: it lies beside the raw as it did
  @Test func aRawAndItsJPEGGoTogether() async throws {
    let raw = try add(raw("a/1.cr2")), jpeg = try add(scan("a/1.jpg"))
    try move("a", "b")
    let (locating, _) = locating()
    locating.locate(raw, at: URL(filePath: at("b/1.cr2")))
    await locating.finished()
    #expect(here() == ["b/1.cr2": raw, "b/1.jpg": jpeg])
  }

  // it is not missing, and may be where it was
  @Test func aPhotoOnADiskThatIsAwayIsNotLookedFor() {
    let away = "/Volumes/No Such Disk \(UUID())/1.cr2"
    #expect(!MissingPhotos.isCertainlyGone(away) && MissingPhotos.isCertainlyGone(at("1.cr2")))
    let photos = MissingPhotos(photos: { [PhotoFile(photo: 1, path: away)] }, isGone: MissingPhotos.isCertainlyGone, isFile: { _, _ in true },
                               locate: { _, _ throws(RemovalProblem) in throw .library })
    #expect(photos.matches(among: ["/a/1.cr2"]).isEmpty)
  }

  @Test func anotherFileIsDoubted() async throws {
    let photo = try add(raw("a/1.cr2"))
    try FileManager.default.removeItem(atPath: at("a/1.cr2"))
    let other = URL(filePath: try scan("a/other.jpg"))
    let doubt = try #require(await PhotoLocating.doubt(photo, other))
    #expect(doubt.name == "1.cr2" && doubt.fileName == "other.jpg" && doubt.fileTaken == nil)
    #expect(doubt.taken.map { abs($0.timeIntervalSince(PhotoLibrary.date("2007:09:11 13:53:33")!)) < 1 } == true)
    let (locating, _) = locating()
    locating.locate(photo, at: other, isOther: true)
    await locating.finished()
    #expect(here() == ["a/other.jpg": photo] && stars(photo) == 4)
  }

  @Test func whatIsNotFoundIsSaid() async throws {
    _ = try add(raw("a/1.cr2"))
    try move("a/1.cr2", "away.cr2")
    try FileManager.default.createDirectory(atPath: at("b"), withIntermediateDirectories: true)
    let (locating, undo) = locating()
    var reports: [PhotoLocating.Report] = []
    locating.onFinished = { reports.append($0) }
    locating.locate(folder: at("a"), at: URL(filePath: at("b")))
    await locating.finished()
    #expect(reports.map(\.summary) == ["None of the missing photos were found there."] && reports[0].isProblem && !undo.canUndo)
  }
}

private extension String {
  func also(_ work: (String) throws -> Void) rethrows -> String { try work(self); return self }
}
