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
  @discardableResult private func add(_ path: String, stars: Int = 4) throws -> Int {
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
  private func look(_ saved: SavedFolders? = nil) async -> (located: [RelocatedPhoto], added: Int) {
    // the other tests' are of the same picture
    let own = root.path + "/"
    let new = NewPhotos(saved ?? self.saved, guarded: GuardedFolders(home: "/none", identity: "me"), settle: .milliseconds(20), photos: { PhotoLibrary.files().filter { $0.path.hasPrefix(own) } },
                        add: PhotoLibrary.add, missing: .library())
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

  // undone, only the user can say what it is
  @Test func undoneItStaysApart() async throws {
    _ = saved.take([root])
    let photo = try add(raw("a/1.cr2")), (locating, _) = locating()
    try move("a/1.cr2", "b/1.cr2")
    let step = locating.found(await look().located)
    locating.undo(step)
    await locating.finished()
    #expect(here() == ["a/1.cr2": photo] && step.isUndone)
    try raw("b/new.cr2")
    let next = await look()
    #expect(next.located.isEmpty && next.added == 1 && Set(here().keys) == ["a/1.cr2", "b/new.cr2"])
    // also after a launch
    let later = SavedFolders(in: home), last = await look(later)
    #expect(last.located.isEmpty && last.added == 0 && Set(here().keys) == ["a/1.cr2", "b/new.cr2"])
    // by hand it is added, and is a photo of its own
    try add(at("b/1.cr2"), stars: 0)
    #expect(await look(later).located.isEmpty && here()["a/1.cr2"] == photo && here()["b/1.cr2"] != nil && later.change { $0.letGo.isEmpty })
  }

  /// a photo of folder a that was found in b, and then undone
  private func undone(_ name: String = "1.cr2") async throws -> Int {
    _ = saved.take([root])
    let photo = try add(raw("a/\(name)")), (locating, _) = locating()
    try move("a/\(name)", "b/\(name)")
    locating.undo(locating.found(await look().located))
    await locating.finished()
    #expect(here() == ["a/\(name)": photo])
    return photo
  }

  // Finder's own changes to it
  @Test func aFileThatWasLetGoStaysOutWhereverItIs() async throws {
    let photo = try await undone(), date = Date(timeIntervalSince1970: 1_700_000_000)
    // written anew by another program
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: at("b/1.cr2"))
    #expect(await look().added == 0 && saved.change { $0.letGo.map(\.file) } == [FileID(at("b/1.cr2"))])
    try move("b/1.cr2", "c/1.cr2")
    #expect(await look() == ([], 0) && saved.change { $0.letGo.map(\.to) } == [at("c/1.cr2")])
    try move("c/1.cr2", "c/one.cr2")
    #expect(await look(SavedFolders(in: home)) == ([], 0) && here() == ["a/1.cr2": photo])
  }

  @Test func anotherFileInItsPlaceIsNew() async throws {
    let photo = try await undone()
    try FileManager.default.removeItem(atPath: at("b/1.cr2"))
    #expect(await look() == ([], 0))
    try PhotoTrashTests.picture.write(to: folder("b/1.cr2"))
    // no raw: it is only told by its content
    #expect(await look().located.isEmpty && saved.change { $0.letGo.isEmpty } && here()["a/1.cr2"] == photo)
  }

  @Test func whatWasLetGoIsNewOnceNoPhotoMissesIt() async throws {
    let photo = try await undone()
    _ = try PhotoRemoval.takeOut(photo, to: nil, anyway: true)
    #expect(await look() == ([], 1) && Set(here().keys) == ["b/1.cr2"])
  }

  @Test func whatWasLetGoIsNewOnceThePhotoHasItsFile() async throws {
    let photo = try await undone()
    try FileManager.default.copyItem(atPath: at("b/1.cr2"), toPath: at("a/1.cr2"))
    #expect(await look() == ([], 1) && Set(here().keys) == ["a/1.cr2", "b/1.cr2"] && here()["a/1.cr2"] == photo)
  }

  // its disk was away at undo: what it is was not known
  @Test func aFileThatWasAwayAtUndoIsLetGoToo() async throws {
    _ = saved.take([root])
    let photo = try add(raw("a/1.cr2")), (locating, _) = locating()
    try move("a/1.cr2", "b/1.cr2")
    let step = locating.found(await look().located)
    await locating.finished()
    try FileManager.default.moveItem(atPath: at("b"), toPath: root.path + "-away")
    locating.undo(step)
    await locating.finished()
    #expect(await look() == ([], 0) && saved.change { $0.letGo.map(\.file) } == [nil])
    try FileManager.default.moveItem(atPath: root.path + "-away", toPath: at("b"))
    #expect(await look() == ([], 0) && here() == ["a/1.cr2": photo] && saved.change { $0.letGo.map(\.file) } == [FileID(at("b/1.cr2"))])
  }

  // undone while a look that found it waits
  @Test func aLookUnderWayDoesNotTakeBackAnUndo() async throws {
    _ = saved.take([root])
    let photo = try add(raw("a/1.cr2")), (locating, undo) = locating(), own = root.path + "/"
    try move("a/1.cr2", "b/1.cr2")
    let new = NewPhotos(saved, guarded: GuardedFolders(home: "/none", identity: "me"), settle: .milliseconds(20),
                        photos: { PhotoLibrary.files().filter { $0.path.hasPrefix(own) } }, add: PhotoLibrary.add, missing: .library())
    var holds = 0
    new.hold = {
      holds += 1
      guard holds == 1 else { return }
      locating.locate(photo, at: URL(filePath: own + "b/1.cr2"))
      await locating.finished()
      undo.undo()
      await locating.finished()
    }
    new.look()
    await new.finished()
    #expect(holds > 0 && here() == ["a/1.cr2": photo])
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
    let next = await look()
    #expect(next.located.isEmpty && next.added == 3)
    let now = here()
    #expect(now["b/1.cr2"] == nil && now["c/1.cr2"] == nil && now["a/1.cr2"] == photo && now["a/2.cr2"] == renamed && now["a/s.jpg"] == plain && now["a/3.cr2"] == copied)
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

  // MARK: what only the user can tell

  /// a launch: what is asked about, and by which step
  private func launch(_ files: [PhotoFile]? = nil) async -> (questions: [UnclearQuestion], step: PhotoLocating.Step?, locating: PhotoLocating, undo: UndoManager, saved: SavedFolders, new: NewPhotos) {
    let saved = SavedFolders(in: home), locating = PhotoLocating(saved), undo = UndoManager(), own = root.path + "/"
    undo.groupsByEvent = false
    locating.undoManager = undo
    let new = NewPhotos(saved, guarded: GuardedFolders(home: "/none", identity: "me"), settle: .milliseconds(20),
                        photos: { files ?? PhotoLibrary.files().filter { $0.path.hasPrefix(own) } }, add: PhotoLibrary.add, missing: .library())
    var questions: [UnclearQuestion] = [], step: PhotoLocating.Step?
    locating.onUnclear = { questions.append($0); step = $1 }
    new.onUnclear = { locating.ask($0) }
    new.look()
    await new.finished()
    await locating.finished()
    // not at each look
    new.look()
    await new.finished()
    await locating.finished()
    return (questions, step, locating, undo, saved, new)
  }

  @Test func undoAsksAndTheButtonGivesTheFileAgain() async throws {
    _ = saved.take([root])
    let photo = try add(raw("a/1.cr2")), (locating, undo) = locating()
    try move("a/1.cr2", "b/1.cr2")
    var questions: [UnclearQuestion] = [], reports: [String] = []
    locating.onUnclear = { questions.append($0); #expect($1.isUnclear) }
    locating.onFinished = { reports.append($0.summary) }
    let step = locating.found(await look().located)
    locating.undo(step)
    await locating.finished()
    #expect(questions.map(\.text) == ["“1.cr2” is missing again. Its file seems to be in “b”."] && questions[0].details.isEmpty)
    #expect(questions[0].use == "Use This File" && questions[0].add == "Add as New Photo")
    locating.use(step)
    await locating.finished()
    #expect(here() == ["b/1.cr2": photo] && stars(photo) == 4 && !step.isUnclear && saved.change { $0.letGo.isEmpty && $0.apart.isEmpty })
    #expect(reports == ["“1.cr2” was found."] && undo.canUndo)
    undo.undo()
    await locating.finished()
    #expect(here() == ["a/1.cr2": photo] && questions.count == 2 && step.isUnclear && step.asked == 2)
    undo.redo()
    await locating.finished()
    #expect(here() == ["b/1.cr2": photo] && !step.isUnclear)
  }

  @Test func undoAsksAndTheFileCanBeANewPhoto() async throws {
    let photo = try await undone(), (questions, step, locating, _, saved, new) = await launch()
    #expect(questions.map(\.text) == ["“1.cr2” is missing. Its file seems to be in “b”."])
    var files: [URL] = []
    locating.separate(try #require(step)) { files = $0 }
    await locating.finished()
    #expect(files.map(\.path) == [at("b/1.cr2")] && step?.isUnclear == false)
    // not added yet: it is not lost
    #expect(await launch().questions.count == 1)
    try add(files[0].path, stars: 0)
    new.look()
    await new.finished()
    #expect(here()["a/1.cr2"] == photo && here()["b/1.cr2"] != nil && saved.change { $0.letGo.isEmpty })
    #expect(await launch().questions.isEmpty)
  }

  // moved after the undo, and then again after the question
  @Test func theAnswerFindsAFileThatWasMovedSince() async throws {
    let photo = try await undone()
    try move("b/1.cr2", "c/one.cr2")
    let (questions, step, locating, undo, _, new) = await launch()
    #expect(questions.map(\.text) == ["“1.cr2” is missing. Its file seems to be “one.cr2” in “c”."])
    try move("c/one.cr2", "d/1.cr2")
    new.look()
    await new.finished()
    locating.use(try #require(step))
    await locating.finished()
    #expect(here() == ["d/1.cr2": photo] && stars(photo) == 4)
    undo.undo()
    await locating.finished()
    #expect(here() == ["a/1.cr2": photo])
  }

  @Test func theAnswerNeverTakesAnotherPicture() async throws {
    let photo = try await undone(), (_, step, locating, undo, _, _) = await launch()
    var reports: [String] = []
    locating.onFinished = { reports.append($0.summary) }
    try PhotoTrashTests.picture.write(to: folder("b/1.cr2"))
    locating.use(try #require(step))
    await locating.finished()
    #expect(here() == ["a/1.cr2": photo] && reports == ["“1.cr2” wasn’t found again. The file is another one now."] && !undo.canUndo)
    // and can be given again
    try FileManager.default.removeItem(atPath: at("b/1.cr2"))
    #expect(step?.isUnclear == true)
    locating.use(try #require(step))
    await locating.finished()
    #expect(reports.last == "“1.cr2” wasn’t found again. The file is no longer there.")
    locating.separate(try #require(step)) { _ in Issue.record("there is nothing to add") }
    await locating.finished()
    #expect(reports.last == "The file is no longer there.")
    #expect(await launch().questions.isEmpty)
  }

  // the user chose another picture for it, and undid that
  @Test func anotherPictureIsAskedAboutToo() async throws {
    _ = saved.take([root])
    let photo = try add(raw("a/1.cr2")), other = try scan("a/other.jpg")
    try FileManager.default.removeItem(atPath: at("a/1.cr2"))
    let (locating, undo) = locating(), was = metadata(photo)
    locating.locate(photo, at: URL(filePath: other), isOther: true)
    await locating.finished()
    let its = metadata(photo)
    undo.undo()
    await locating.finished()
    let (questions, step, later, _, _, _) = await launch()
    #expect(questions.map(\.text) == ["“1.cr2” is missing. Its file seems to be “other.jpg” in “a”."] && here() == ["a/1.cr2": photo])
    later.use(try #require(step))
    await later.finished()
    #expect(here() == ["a/other.jpg": photo] && metadata(photo) == its && its != was)
  }

  @Test func ofSeveralCopiesTheFullerFolderGoesFirst() async throws {
    _ = saved.take([root])
    let one = try add(raw("a/1.cr2")), two = try add(raw("a/x/2.cr2"))
    try FileManager.default.copyItem(atPath: at("a"), toPath: at("b"))
    try raw("c/1.cr2")
    try FileManager.default.removeItem(atPath: at("a"))
    try move("b/x/2.cr2", "b/x/2.cr2.away")
    // the newest copy is not in the folder with most
    try move("b/x/2.cr2.away", "b/x/2.cr2")
    try raw("d/1.cr2")
    let (questions, step, locating, undo, saved, new) = await launch()
    // the second is certain, and is b's
    #expect(here() == ["a/1.cr2": one, "b/x/2.cr2": two])
    #expect(questions.map(\.text) == ["“1.cr2” is missing. Its file seems to be in “d” or 2 other folders."])
    #expect(questions.first?.details == ["There are 3 copies. “Use This File” takes the newest."] && questions.first?.add == "Add as New Photos")
    locating.use(try #require(step))
    await locating.finished()
    #expect(here() == ["d/1.cr2": one, "b/x/2.cr2": two] && stars(one) == 4)
    // the others are new
    new.look()
    await new.finished()
    #expect(Set(here().keys) == ["d/1.cr2", "b/x/2.cr2", "b/1.cr2", "c/1.cr2"])
    undo.undo()
    await locating.finished()
    #expect(here()["a/1.cr2"] == one && here()["d/1.cr2"] == nil && saved.change { $0.letGo.count } == 1)
  }

  @Test func copiesCanAllBeNewPhotos() async throws {
    _ = saved.take([root])
    let photo = try add(raw("a/1.cr2"))
    try move("a/1.cr2", "b/1.cr2")
    try raw("c/1.cr2")
    let (_, step, locating, _, _, new) = await launch()
    var files: [URL] = []
    locating.separate(try #require(step)) { files = $0 }
    await locating.finished()
    #expect(Set(files.map(\.path)) == [at("b/1.cr2"), at("c/1.cr2")])
    try add(at("b/1.cr2"), stars: 0)
    try FileManager.default.removeItem(atPath: at("c/1.cr2"))
    new.look()
    await new.finished()
    // it is no longer the only one it could be
    #expect(here()["a/1.cr2"] == photo && here()["b/1.cr2"] != nil)
    #expect(await launch().questions.isEmpty)
  }

  // a click on one row, which has one of the copies
  @Test func aLookInOneFolderSeesTheCopiesInOthers() async throws {
    _ = saved.take([URL(filePath: try raw("b/1.cr2")).deletingLastPathComponent(), URL(filePath: try raw("c/1.cr2")).deletingLastPathComponent()])
    let photo = try add(raw("a/1.cr2")), own = root.path + "/"
    try FileManager.default.removeItem(atPath: at("a/1.cr2"))
    let new = NewPhotos(saved, guarded: GuardedFolders(home: "/none", identity: "me"), settle: .milliseconds(20),
                        photos: { PhotoLibrary.files().filter { $0.path.hasPrefix(own) } }, add: PhotoLibrary.add, missing: .library())
    var unclear: [UnclearPhoto] = []
    new.onUnclear = { unclear += $0 }
    new.look(in: at("b"))
    await new.finished()
    #expect(here() == ["a/1.cr2": photo] && unclear.map(\.files.count) == [2])
  }

  // the disk of the files is away, or the row of their folder
  @Test func whatIsAwayIsAskedAboutOnceItIsThere() async throws {
    let photo = try await undone()
    try FileManager.default.moveItem(atPath: at("b"), toPath: root.path + "-disk")
    let (questions, _, locating, _, saved, new) = await launch()
    #expect(questions.isEmpty)
    var later: [UnclearQuestion] = []
    locating.onUnclear = { question, _ in later.append(question) }
    _ = saved.remove(root.path)
    try FileManager.default.moveItem(atPath: root.path + "-disk", toPath: at("b"))
    new.look()
    await new.finished()
    await locating.finished()
    #expect(later.count == 1 && here() == ["a/1.cr2": photo])
  }

  @Test func threeHundredAreOneQuestion() async throws {
    let names = (1...300).map { "\($0).jpg" }
    let photos = names.enumerated().map { PhotoFile(photo: $0 + 1, path: at("a/\($1)")) }
    var files: [String] = []
    for name in names { files += [try scan("b/\(name)"), try scan("c/\(name)")] }
    let missing = MissingPhotos(isGone: MissingPhotos.isCertainlyGone, isFile: { _, _ in true }, locate: { _, _ throws(RemovalProblem) in throw .library })
    _ = saved.take([root])
    let new = NewPhotos(saved, guarded: GuardedFolders(home: "/none", identity: "me"), settle: .milliseconds(20), photos: { photos },
                        add: { _ in .failed("It is not to be added.") }, missing: missing)
    var asked: [[UnclearPhoto]] = []
    new.onUnclear = { asked.append($0) }
    for _ in 1...2 {
      new.look()
      await new.finished()
    }
    let unclear = try #require(asked.first)
    #expect(asked.count == 1 && unclear.count == 300 && Set(unclear.flatMap(\.files)) == Set(files))
    let question = UnclearQuestion(unclear, isAgain: false), chosen = unclear.chosen()
    #expect(question.text == "300 photos are missing. Their files seem to be in “c” and “b”.")
    #expect(question.details == ["Each has more than one copy. “Use These Files” takes those in the folder with most of the photos, or else the newest."])
    #expect(chosen.count == 300 && chosen.allSatisfy { $0.file.hasPrefix(at("c/")) })
    // one more there: all of them come from it
    let extra = UnclearPhoto(photo: 301, from: at("a/x/301.jpg"), files: [at("b/x/301.jpg")])
    #expect((unclear + [extra]).chosen().allSatisfy { $0.file.hasPrefix(at("b/")) })
    // two with one name each get a file of their own
    let twins = [UnclearPhoto(photo: 1, from: "/a/1.jpg", files: ["/b/1.jpg", "/c/1.jpg"]), UnclearPhoto(photo: 2, from: "/z/1.jpg", files: ["/b/1.jpg", "/c/1.jpg"])]
    #expect(Set(twins.chosen().map(\.file)).count == 2)
  }

  // folders.json of a version before, and what a version before does with ours
  @Test func theFileOfTheFoldersIsReadByBoth() async throws {
    _ = try await undone()
    let file = home.appending(path: "folders.json")
    var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    #expect((json["letGo"] as? [Any])?.count == 1 && (json["notes"] as? [String: Any])?.isEmpty == true)
    json["letGo"] = nil
    try JSONSerialization.data(withJSONObject: json).write(to: file)
    let old = SavedFolders(in: home).change { $0 }
    #expect(old.letGo.isEmpty && old.apart.count == 1 && old.places.map(\.path) == [root.path])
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
    // and still do, for the one that was added there
    #expect(rows() == ["a", "b"] && here() == ["a/x/1.cr2": one, "a/s.jpg": plain, "b/new.cr2": here()["b/new.cr2"]])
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
    let photos = MissingPhotos(isGone: MissingPhotos.isCertainlyGone, isFile: { _, _ in true },
                               locate: { _, _ throws(RemovalProblem) in throw .library })
    #expect(photos.matches(among: ["/a/1.cr2"], of: [PhotoFile(photo: 1, path: away)]).isEmpty)
  }

  @Test func anotherFileIsDoubted() async throws {
    let photo = try add(raw("a/1.cr2"))
    try FileManager.default.removeItem(atPath: at("a/1.cr2"))
    let other = URL(filePath: try scan("a/other.jpg"))
    let doubt = try #require(await PhotoLocating.doubt(photo, other))
    #expect(doubt.name == "1.cr2" && doubt.fileName == "other.jpg" && doubt.fileTaken == nil)
    #expect(doubt.taken.map { abs($0.timeIntervalSince(PhotoLibrary.date("2007:09:11 13:53:33")!)) < 1 } == true)
    let (locating, undo) = locating(), was = metadata(photo)
    locating.locate(photo, at: other, isOther: true)
    await locating.finished()
    #expect(here() == ["a/other.jpg": photo] && stars(photo) == 4)
    // its date, camera and size go along with undo and redo
    let its = metadata(photo)
    #expect(its != was)
    undo.undo()
    await locating.finished()
    #expect(here() == ["a/1.cr2": photo] && metadata(photo) == was)
    undo.redo()
    await locating.finished()
    #expect(here() == ["a/other.jpg": photo] && metadata(photo) == its && stars(photo) == 4)
  }

  private func metadata(_ photo: Int) -> [Substring] {
    let text = dte_test_rows(Int32(photo))
    defer { dte_free(text) }
    return String(cString: text!).split(separator: " ").filter { part in
      ["datetime_taken=", "camera_id=", "model_id=", "maker_id=", "width=", "height="].contains { part.hasPrefix($0) }
    }
  }

  // MARK: undo and what the user did meanwhile

  private func rows() -> [String] { saved.change { $0.places.map { String($0.path.dropFirst(root.path.count + 1)) }.sorted() } }
  private func folder(_ path: String) -> URL { URL(filePath: at(path)) }

  @Test func aRowOfTheUsersStaysWithUndo() async throws {
    let one = try add(raw("a/1.cr2"))
    _ = saved.take([folder("a")])
    try move("a", "b")
    _ = saved.take([folder("b")])
    // what is not to be added, there too
    saved.leaveOut([at("b/1.cr2"), at("b/2.cr2")], trashed: false)
    let was = saved.change { $0 }, (locating, undo) = locating()
    locating.locate(folder: at("a"), at: folder("b"))
    await locating.finished()
    #expect(rows() == ["b"] && here() == ["b/1.cr2": one])
    for _ in 1...2 {
      undo.undo()
      await locating.finished()
      #expect(rows() == ["a", "b"] && here() == ["a/1.cr2": one] && saved.change { $0.notes } == was.notes)
      #expect(saved.change { $0.places.first { $0.path == at("b") } } == was.places.last)
      undo.redo()
      await locating.finished()
      #expect(rows() == ["b"] && here() == ["b/1.cr2": one] && saved.change { Array($0.notes.keys) } == [at("b/2.cr2")])
    }
  }

  // photos were added there meanwhile, in a folder within it too
  @Test func aRowStaysWithUndoForWhatWasAddedThere() async throws {
    let one = try add(raw("a/1.cr2"))
    _ = saved.take([folder("a")])
    try move("a", "b")
    let (locating, undo) = locating()
    locating.locate(folder: at("a"), at: folder("b"))
    await locating.finished()
    try raw("b/sub/new.cr2")
    #expect(await look().added == 1)
    let new = try #require(here()["b/sub/new.cr2"])
    for _ in 1...2 {
      undo.undo()
      await locating.finished()
      #expect(rows() == ["a", "b"] && here()["a/1.cr2"] == one && here()["b/sub/new.cr2"] == new)
      undo.redo()
      await locating.finished()
      #expect(rows() == ["b"] && here() == ["b/1.cr2": one, "b/sub/new.cr2": new])
    }
    undo.undo()
    await locating.finished()
    // it is looked through: the next one is found. what was let go of is added by hand
    try raw("b/next.cr2")
    #expect(await look().added == 1)
    try add(at("b/1.cr2"), stars: 0)
    #expect(Set(here().keys) == ["a/1.cr2", "b/1.cr2", "b/next.cr2", "b/sub/new.cr2"] && rows() == ["a", "b"])
    // that one is one with the first again, and then two
    undo.redo()
    await locating.finished()
    #expect(rows() == ["b"] && here()["b/1.cr2"] == one && here()["a/1.cr2"] == nil)
    undo.undo()
    await locating.finished()
    #expect(rows() == ["a", "b"] && here()["a/1.cr2"] == one && here()["b/1.cr2"] != nil)
  }

  // it was there already, for the photos that were found
  @Test func aRowTheUserAddsAfterwardsStaysWithUndo() async throws {
    try add(raw("a/1.cr2"))
    _ = saved.take([folder("a")])
    try move("a", "b")
    let (locating, undo) = locating()
    locating.locate(folder: at("a"), at: folder("b"))
    await locating.finished()
    _ = saved.take([folder("b")])
    undo.undo()
    await locating.finished()
    #expect(rows() == ["a", "b"])
  }

  @Test func aRowTheUserAddsOrRemovesBeforeRedoIsLeft() async throws {
    try add(raw("a/1.cr2"))
    _ = saved.take([folder("a")])
    try move("a", "b")
    let (locating, undo) = locating()
    locating.locate(folder: at("a"), at: folder("b"))
    await locating.finished()
    undo.undo()
    await locating.finished()
    #expect(rows() == ["a"])
    _ = saved.remove(at("a"))
    _ = saved.take([folder("b")])
    undo.redo()
    await locating.finished()
    undo.undo()
    await locating.finished()
    #expect(rows() == ["b"] && Set(here().keys) == ["a/1.cr2"])
  }

  @Test func whatCannotGoBackKeepsItsRow() async throws {
    let one = try add(raw("a/1.cr2")), two = try add(raw("a/2.cr2"))
    _ = saved.take([folder("a")])
    try move("a", "b")
    let (locating, undo) = locating()
    var reports: [PhotoLocating.Report] = []
    locating.onFinished = { reports.append($0) }
    locating.locate(folder: at("a"), at: folder("b"))
    await locating.finished()
    let other = try add(raw("a/2.cr2"))
    undo.undo()
    await locating.finished()
    #expect(here() == ["a/1.cr2": one, "a/2.cr2": other, "b/2.cr2": two] && rows() == ["a", "b"])
    #expect(saved.change { $0.apart } == [MissingPhotos.pair(at("a/1.cr2"), at("b/1.cr2"))])
    #expect(reports.count == 2 && reports.last?.summary == "1 of 2 photos wasn’t put back." && reports.last?.isProblem == true)
    #expect(reports.last?.failures == [FileFailure(path: at("b/2.cr2"), reason: "Another photo was added where it was.")])
    // once that one is away
    let step = try #require(reports.last?.again)
    #expect(step.isStuck)
    _ = try PhotoRemoval.takeOut(other, to: nil, anyway: true)
    try FileManager.default.removeItem(atPath: at("a"))
    locating.undo(step)
    await locating.finished()
    let undone = ["a/1.cr2": one, "a/2.cr2": two]
    #expect(here() == undone && rows() == ["a"] && !step.isStuck && reports.count == 2 && saved.change { $0.apart.count } == 2)
    undo.redo()
    await locating.finished()
    #expect(here() == ["b/1.cr2": one, "b/2.cr2": two] && rows() == ["b"])
    undo.undo()
    await locating.finished()
    #expect(here() == undone && rows() == ["a"])
  }

  // the first was found alone, the rest later: each is a step of its own
  @Test func aRowStaysForWhatAnotherStepFound() async throws {
    let one = try add(raw("a/1.cr2")), two = try add(raw("a/2.cr2"))
    _ = saved.take([folder("a")])
    try move("a/1.cr2", "b/1.cr2")
    let (locating, undo) = locating()
    locating.locate(one, at: folder("b/1.cr2"))
    await locating.finished()
    try move("a/2.cr2", "b/2.cr2")
    try FileManager.default.removeItem(atPath: at("a"))
    locating.locate(two, at: folder("b/2.cr2"))
    await locating.finished()
    #expect(rows() == ["b"])
    undo.undo()
    await locating.finished()
    #expect(here() == ["b/1.cr2": one, "a/2.cr2": two] && rows() == ["a", "b"])
  }

  // the user took it out of the library meanwhile
  @Test func whatIsNotInTheLibraryIsNotTriedAgain() async throws {
    let photo = try add(raw("a/1.cr2"))
    _ = saved.take([folder("a")])
    try move("a", "b")
    let (locating, undo) = locating()
    var reports: [PhotoLocating.Report] = []
    locating.onFinished = { reports.append($0) }
    locating.locate(folder: at("a"), at: folder("b"))
    await locating.finished()
    _ = try PhotoRemoval.takeOut(photo, to: nil, anyway: true)
    undo.undo()
    await locating.finished()
    #expect(reports.last?.summary == "“1.cr2” wasn’t put back. It’s no longer in the library." && reports.last?.again == nil)
    #expect(rows() == ["b"] && saved.change { $0.apart.isEmpty })
  }

  @Test func aRedoThatFailsIsSaid() async throws {
    let one = try add(raw("a/1.cr2")), two = try add(raw("a/2.cr2"))
    _ = saved.take([folder("a")])
    try move("a", "b")
    let (locating, undo) = locating()
    var reports: [PhotoLocating.Report] = []
    locating.onFinished = { reports.append($0) }
    locating.locate(folder: at("a"), at: folder("b"))
    await locating.finished()
    undo.undo()
    await locating.finished()
    try move("b/2.cr2", "away.cr2")
    undo.redo()
    await locating.finished()
    // each has a row still
    #expect(here() == ["b/1.cr2": one, "a/2.cr2": two] && rows() == ["a", "b"])
    #expect(reports.count == 2 && reports.last?.summary == "1 of 2 photos wasn’t found again.")
    #expect(reports.last?.failures == [FileFailure(path: at("b/2.cr2"), reason: "The file is no longer there.")])
    // it is as undo left it
    #expect(saved.change { $0.apart } == [MissingPhotos.pair(at("a/2.cr2"), at("b/2.cr2"))])
    undo.undo()
    await locating.finished()
    #expect(here() == ["a/1.cr2": one, "a/2.cr2": two] && rows() == ["a"])
    // nothing is left of it
    try FileManager.default.removeItem(atPath: at("b"))
    undo.redo()
    await locating.finished()
    #expect(here() == ["a/1.cr2": one, "a/2.cr2": two] && rows() == ["a"] && !undo.canUndo)
  }

  // the window let go of the photo of that file: it hears of the end in any case
  @Test func aLocateThatFailsEndsToo() async throws {
    let photo = try add(raw("a/1.cr2")), (locating, undo) = locating()
    var events: [String] = []
    locating.prepare = { events.append("prepare \($0.count)") }
    locating.onChange = { events.append("change \($0.count) \($1)") }
    locating.onFinished = { events.append($0.failure == nil ? "found" : "failed") }
    locating.locate(photo, at: folder("a/1.cr2"))
    await locating.finished()
    #expect(events == ["prepare 1", "change 0 false", "failed"] && !undo.canUndo && here() == ["a/1.cr2": photo])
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
