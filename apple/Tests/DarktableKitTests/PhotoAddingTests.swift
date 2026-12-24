import CDTEngine
import Foundation
import Synchronization
import ImageIO
import Testing
@testable import DarktableKit

/// an empty folder of a test's own, by its real path
func emptyFolder(_ name: String = "folder") -> URL {
  let url = Fixture.scratch.appending(path: "\(name)-\(UUID().uuidString)")
  try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return URL(filePath: PhotoFiles.realPath(url.path)!)
}

@discardableResult func makeFile(_ url: URL, _ text: String = "x") -> URL {
  try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try! Data(text.utf8).write(to: url)
  return url
}

struct PhotoFilesTests {
  let root = emptyFolder()

  func found(_ urls: URL...) -> [String] {
    PhotoFiles(in: urls).paths.map { String($0.dropFirst(root.path.count + 1)) }
  }

  @Test func subfoldersAreIncludedAndOthersPassedOver() {
    for name in ["b/2.ARW", "b/10.arw", "b/10.arw.xmp", "a/1.jpg", "a/deep/er/3.CR2", "a/notes.txt", ".hidden.jpg", ".hidden/4.jpg",
                 "a/._1.jpg", "Photos.photoslibrary/originals/5.jpg", "a/README", "a/1.jpgx"] { makeFile(root.appending(path: name)) }
    #expect(found(root) == ["a/1.jpg", "a/deep/er/3.CR2", "b/2.ARW", "b/10.arw"])
    #expect(found(root.appending(path: "Photos.photoslibrary")) == [])
    #expect(PhotoFiles(in: []).paths.isEmpty)
  }

  @Test func whatIsReachedTwiceIsThereOnce() throws {
    makeFile(root.appending(path: "a/1.jpg"))
    makeFile(root.appending(path: "a/2.jpg"))
    let fm = FileManager.default
    try fm.createSymbolicLink(at: root.appending(path: "link.jpg"), withDestinationURL: root.appending(path: "a/1.jpg"))
    try fm.createSymbolicLink(at: root.appending(path: "folder"), withDestinationURL: root.appending(path: "a"))
    try fm.createSymbolicLink(at: root.appending(path: "gone.jpg"), withDestinationURL: root.appending(path: "none.jpg"))
    #expect(found(root, root.appending(path: "a/2.jpg"), root.appending(path: "a")) == ["a/1.jpg", "a/2.jpg"])
    // a link that is asked for itself is followed
    #expect(found(root.appending(path: "folder")) == ["a/1.jpg", "a/2.jpg"])
  }

  @Test func aFolderThatCannotBeOpenedIsTold() throws {
    makeFile(root.appending(path: "a/1.jpg"))
    makeFile(root.appending(path: "b/2.jpg"))
    let closed = root.appending(path: "b")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path) }
    let files = PhotoFiles(in: [root])
    #expect(files.paths.count == 1 && files.closed == [closed.path])
  }

  @Test func itStopsWhenCanceled() {
    for i in 0..<50 { makeFile(root.appending(path: "\(i).jpg")) }
    var asked = 0
    #expect(PhotoFiles(in: [root]) { asked += 1; return asked > 10 }.paths.count < 11)
  }
}

@MainActor struct PhotoAddingTests {
  /// a library that has the photos of `known`, and cannot read any named bad
  final class Library: Sendable {
    let asked = Mutex<[String]>([])
    let known: Set<String>
    let took: Duration
    /// after so many it waits for `goOn`
    let holdsAfter: Int
    let goOn = Mutex(false)
    init(known: Set<String> = [], took: Duration = .zero, holdsAfter: Int = .max) {
      (self.known, self.took, self.holdsAfter) = (known, took, holdsAfter)
    }

    func add(_ path: String) -> AddOutcome {
      let name = (path as NSString).lastPathComponent
      let id = asked.withLock { $0.append(name); return $0.count }
      if took > .zero { Thread.sleep(forTimeInterval: took / .seconds(1)) }
      let limit = ContinuousClock.now + .seconds(60)
      while id > holdsAfter, !goOn.withLock({ $0 }), ContinuousClock.now < limit { usleep(1000) }
      if name.hasPrefix("bad") { return .failed("Bad.") }
      let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent == "b" ? 2 : 1
      return known.contains(name) ? .known(photo: id, folder: folder) : .added(photo: id, folder: folder)
    }
  }
  let root = emptyFolder()

  func adding(_ library: Library, stays: Duration = .seconds(60)) -> PhotoAdding { PhotoAdding(noteStays: stays) { library.add($0) } }
  func report(_ a: PhotoAdding) -> AddReport? { if case .finished(let r) = a.phase { r } else { nil } }

  @Test func oneBadFileDoesNotStopTheRest() async throws {
    for n in ["1.jpg", "2.jpg", "bad.jpg", "z.jpg"] { makeFile(root.appending(path: n)) }
    let a = adding(Library(known: ["2.jpg"]))
    var told: [Int] = [], finished = 0
    a.onAdded = { told += $0 }
    a.onFinished = { _ in finished += 1 }
    a.add([root])
    #expect(a.isRunning)
    await a.finished()
    let r = try #require(report(a))
    #expect(r.added == [1, 4] && r.known == [2] && r.failures.map(\.name) == ["bad.jpg"] && !r.isCanceled)
    #expect(told == [1, 4] && finished == 1)
    #expect(r.source == .folder(1))
  }

  @Test func whatIsShownOfIt() {
    func source(_ added: [Int], _ known: [Int], _ folders: Set<Int>, one: Bool) -> PhotoSource? {
      var r = AddReport()
      (r.added, r.known, r.folders, r.isOneFolder) = (added, known, folders, one)
      (r.began, r.ended) = (Date(timeIntervalSince1970: 1), Date(timeIntervalSince1970: 2))
      return r.source
    }
    let imported = PhotoSource.added(from: Date(timeIntervalSince1970: 1), to: Date(timeIntervalSince1970: 2), photos: [1...1])
    #expect(source([1], [2], [7], one: true) == .folder(7))
    #expect(source([1], [2], [7, 8], one: true) == imported)
    #expect(source([1], [], [7], one: false) == imported)
    #expect(source([], [2], [7], one: false) == .folder(7))
    #expect(source([], [2], [7, 8], one: false) == nil)
    #expect(source([], [], [], one: true) == nil)
  }

  @Test func canceledItKeepsWhatWasAdded() async throws {
    for i in 0..<200 { makeFile(root.appending(path: "\(i).jpg")) }
    // the other tests can keep the main actor from hearing of the first ones
    // for seconds
    let library = Library(took: .milliseconds(20), holdsAfter: 10)
    let a = adding(library)
    var told = 0
    a.onAdded = {
      told += $0.count
      a.cancel()
      library.goOn.withLock { $0 = true }
    }
    a.add([root])
    await a.finished()
    let r = try #require(report(a))
    #expect(r.isCanceled && r.added.count > 0 && r.added.count < 200)
    #expect(r.added.count == library.asked.withLock(\.count) && told == r.added.count)
  }

  // the search is cut short before a photo is found
  @Test func canceledWhileItLooksItDoesNotSayThereIsNothing() async throws {
    makeFile(root.appending(path: "1.jpg"))
    let looks = DispatchSemaphore(value: 0), goOn = DispatchSemaphore(value: 0)
    let a = PhotoAdding(noteStays: .seconds(60), look: { urls, isCanceled in
      looks.signal()
      goOn.wait()
      return PhotoFiles(in: urls, isCanceled: isCanceled)
    }, add: Library().add)
    a.add([root])
    await withCheckedContinuation { began in DispatchQueue.global().async { looks.wait(); began.resume() } }
    a.cancel()
    goOn.signal()
    await a.finished()
    let canceled = try #require(report(a))
    #expect(canceled.isCanceled && canceled.added.isEmpty)
    // and one with nothing to find was not
    goOn.signal()
    a.add([emptyFolder()])
    await a.finished()
    #expect(report(a)?.isCanceled == false)
  }

  @Test func whatCannotBeReachedIsTold() async throws {
    let gone = root.appending(path: "gone")
    try FileManager.default.createSymbolicLink(at: root.appending(path: "link.jpg"), withDestinationURL: root.appending(path: "none.jpg"))
    let a = adding(Library())
    a.add([gone, root.appending(path: "link.jpg")])
    await a.finished()
    #expect(report(a)?.failures.map(\.name) == ["gone", "link.jpg"])
  }

  @Test func moreCanBeAskedForOnTheWay() async throws {
    for i in 0..<30 { makeFile(root.appending(path: "a/\(i).jpg")) }
    makeFile(root.appending(path: "b/x.jpg"))
    let a = adding(Library(took: .milliseconds(5)))
    var finished = 0
    a.onFinished = { _ in finished += 1 }
    a.add([root.appending(path: "a")])
    a.add([root.appending(path: "b")])
    await a.finished()
    let r = try #require(report(a))
    #expect(r.added.count == 31 && r.folders == [1, 2] && !r.isOneFolder && finished == 1)
    // and again once it is over
    a.add([root.appending(path: "b")])
    await a.finished()
    #expect(report(a)?.added.count == 1 && finished == 2)
  }

  @Test func theNoteGoesByItselfUnlessSomethingFailed() async {
    makeFile(root.appending(path: "a/1.jpg"))
    makeFile(root.appending(path: "b/bad.jpg"))
    let a = adding(Library(), stays: .milliseconds(1))
    a.add([root.appending(path: "a")])
    await until { a.phase == .idle }
    a.add([root.appending(path: "b")])
    await a.finished()
    try? await Task.sleep(for: .milliseconds(50))
    #expect(report(a)?.failures.count == 1)
    a.dismissNote()
    #expect(a.phase == .idle)
  }

  @Test func theLastImportIsKeptWithItsLibrary() {
    #expect(LastImport(in: root) == nil)
    var r = AddReport()
    (r.added, r.began, r.ended) = ([7, 3, 4, 9, 5], Date(timeIntervalSince1970: 5.25), Date(timeIntervalSince1970: 7))
    #expect(r.last?.photos == [3...5, 7...7, 9...9])
    r.last?.save(in: root)
    #expect(LastImport(in: root) == r.last)
    // as it was kept before
    makeFile(root.appending(path: "last-import.json"), #"{"began":1,"ended":2}"#)
    #expect(LastImport(in: root)?.source == .added(from: Date(timeIntervalSinceReferenceDate: 1), to: Date(timeIntervalSinceReferenceDate: 2)))
  }
}

/// in darktable's library
@Suite(.serialized) @MainActor struct LibraryAddTests {
  let root = emptyFolder("añadir _1%")

  init() { _ = Fixture.engine }

  /// a photo of another moment each: no two files are the same
  func raw(_ name: String) throws -> String {
    let to = root.appending(path: name)
    try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(atPath: Fixture.raw, toPath: to.path)
    return to.path
  }
  func id(_ o: AddOutcome) -> Int? { if case .added(let p, _) = o { p } else { nil } }
  func known(_ o: AddOutcome) -> Int? { if case .known(let p, _) = o { p } else { nil } }
  func names() throws -> [String] { try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted() }

  @Test func addedOnceWithItsDateAndNothingWritten() async throws {
    let path = try raw("a/1.cr2")
    let began = Date.now
    let photo = try #require(id(PhotoLibrary.add(path)))
    #expect(known(PhotoLibrary.add(path)) == photo)
    let listed = await PhotoLibrary.photos(in: .added(from: began, to: .now)).filter { $0.id == photo }
    #expect(listed.count == 1 && listed[0].name == "1.cr2" && !listed[0].isEdited && listed[0].marks == PhotoMarks())
    #expect(listed[0].captured != nil)
    #expect(await PhotoLibrary.photos(in: .added(from: began.addingTimeInterval(-9), to: began)).allSatisfy { $0.id != photo })
    let folder = await PhotoLibrary.folders().first { $0.id == listed[0].folder }
    #expect(folder?.path == root.path + "/a" && folder?.count == 1)
    #expect(try names() == ["a", "a/1.cr2"])
    // and it opens
    #expect(Fixture.engine.open(photo: photo) != nil)
  }

  // they were passed over, and gone with the next write of the sidecar
  @Test func theTextsOfItsSidecarStay() throws {
    let path = try raw("t/1.cr2"), other = root.path + "/t/2.cr2"
    let photo = try #require(id(PhotoLibrary.add(path)))
    #expect(try #require(Fixture.engine.open(photo: photo)).write(.text(.title, "Dunes")))
    for end in ["", ".xmp"] { try FileManager.default.copyItem(atPath: path + end, toPath: other + end) }
    let added = try #require(id(PhotoLibrary.add(other)))
    #expect(PhotoMarks(stars: 2, flag: .none, labels: []).write(image: added))
    #expect(Fixture.engine.open(photo: added)?.photoInfo(path: other)[.title] == "Dunes")
    #expect(try String(contentsOfFile: other + ".xmp", encoding: .utf8).contains("Dunes"))
  }

  // of a photo added before they were read
  @Test func textsTheLibraryLacksOutliveTheNextSidecar() throws {
    let path = try raw("t/3.cr2"), sidecar = path + ".xmp"
    let photo = try #require(id(PhotoLibrary.add(path)))
    let session = try #require(Fixture.engine.open(photo: photo))
    let texts = { () -> [String] in
      let info = session.photoInfo(path: path)
      return [info[.title], info[.creator]]
    }
    #expect(session.write(.text(.title, "Dunes")) && session.write(.text(.creator, "Ansel")))
    #expect(dte_library_exec("DELETE FROM main.meta_data WHERE id = \(photo)") == 0)
    #expect(texts() == ["", ""])
    #expect(PhotoMarks(stars: 2, flag: .none, labels: []).write(image: photo))
    #expect(texts() == ["Dunes", "Ansel"])
    let written = try String(contentsOfFile: sidecar, encoding: .utf8)
    #expect(written.contains("Dunes") && written.contains("Ansel"))
    // an edit is written another way
    #expect(dte_library_exec("DELETE FROM main.meta_data WHERE id = \(photo)") == 0)
    session.set(op: "exposure", field: "exposure", value: 1.25)
    #expect(session.save() && texts() == ["Dunes", "Ansel"])

    // one that was cleared stays so, also if the sidecar could not be told
    #expect(session.write(.text(.title, "")))
    #expect(PhotoMarks(stars: 3, flag: .none, labels: []).write(image: photo))
    #expect(texts() == ["", "Ansel"])
    let folder = (path as NSString).deletingLastPathComponent
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
    #expect(!session.write(.text(.creator, "")))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
    #expect(PhotoMarks(stars: 4, flag: .none, labels: []).write(image: photo))
    let last = try String(contentsOfFile: sidecar, encoding: .utf8)
    #expect(texts() == ["", ""] && !last.contains("Ansel"))
  }

  // a card is copied, and a folder added meanwhile
  @Test func twoImportsAtOnceAreToldApart() async throws {
    var card = AddReport(), folder = AddReport()
    (card.began, folder.began) = (.now, .now)
    for i in 0..<4 {
      let path = try raw("both/\(i).cr2")
      if i % 2 == 0 { card.note(PhotoLibrary.add(path), of: path) } else { folder.note(PhotoLibrary.add(path), of: path) }
    }
    (card.ended, folder.ended) = (.now, .now)
    for report in [card, folder] {
      let source = try #require(report.lastImport)
      #expect(report.added.count == 2)
      #expect(await Set(PhotoLibrary.photos(in: source).map(\.id)) == Set(report.added))
      #expect(await PhotoLibrary.counts(of: [source]) == [source: 2])
    }
  }

  @Test func theEditsAndStarsOfASidecarComeAlong() async throws {
    let first = Fixture.raw
    do {
      let s = try #require(Fixture.engine.open(path: first))
      #expect(s.set(op: "exposure", field: "exposure", value: 1.5))
      #expect(s.save())
      var marks = PhotoMarks()
      marks.rate(4)
      marks.set(.pick)
      #expect(marks.write(image: s.libraryID))
    }
    let path = root.appending(path: "1.cr2").path
    try FileManager.default.copyItem(atPath: first, toPath: path)
    try FileManager.default.copyItem(atPath: first + ".xmp", toPath: path + ".xmp")
    let before = FileManager.default.contents(atPath: path + ".xmp")
    let photo = try #require(id(PhotoLibrary.add(path)))
    #expect(FileManager.default.contents(atPath: path + ".xmp") == before)
    let listed = try #require(await PhotoLibrary.photos(in: .all).first { $0.id == photo })
    #expect(listed.isEdited && listed.marks.stars == 4 && listed.marks.flag == .pick)
    let s = try #require(Fixture.engine.open(photo: photo))
    #expect(s.get(op: "exposure", field: "exposure") == 1.5)
    // sidecars are written again: the setting for the import is taken back
    #expect(s.set(op: "exposure", field: "exposure", value: 0.5))
    #expect(s.save())
    #expect(FileManager.default.contents(atPath: path + ".xmp") != before)
  }

  // it stays as the library has it, whatever its sidecar says now
  @Test func aPhotoTheLibraryHasKeepsItsEditsAndMarks() async throws {
    let path = try raw("1.cr2")
    let photo = try #require(id(PhotoLibrary.add(path)))
    var marks = PhotoMarks()
    marks.rate(3)
    #expect(marks.write(image: photo))
    let xmp = try String(contentsOfFile: path + ".xmp", encoding: .utf8)
    #expect(xmp.contains("xmp:Rating=\"3\""))
    try xmp.replacing("xmp:Rating=\"3\"", with: "xmp:Rating=\"1\"").write(toFile: path + ".xmp", atomically: true, encoding: .utf8)
    #expect(known(PhotoLibrary.add(path)) == photo)
    #expect(PhotoMarks.read(image: photo)?.stars == 3)
  }

  @Test func oneFileByTwoWaysIsOnePhoto() async throws {
    let path = try raw("a/1.cr2")
    try FileManager.default.createSymbolicLink(atPath: root.path + "/way", withDestinationPath: root.path + "/a")
    // opened through the link, as /tmp is one to /private/tmp
    let opened = try #require(Fixture.engine.open(path: root.path + "/way/1.cr2")).libraryID
    #expect(known(PhotoLibrary.add(path)) == opened)
    #expect(known(PhotoLibrary.add(root.path + "/way/1.cr2")) == opened)
    // and the other way round
    let second = try raw("a/2.cr2")
    let added = try #require(id(PhotoLibrary.add(second)))
    #expect(Fixture.engine.open(path: root.path + "/way/2.cr2")?.libraryID == added)
  }

  // the folder's name is the same both ways: it stays one row of the sidebar
  @Test func aFolderByTwoWaysIsOneFolder() async throws {
    _ = try raw("one/shoot/1.cr2")
    try FileManager.default.createSymbolicLink(atPath: root.path + "/two", withDestinationPath: root.path + "/one")
    let opened = try #require(Fixture.engine.open(path: root.path + "/two/shoot/1.cr2")).libraryID
    let added = try #require(id(PhotoLibrary.add(try raw("one/shoot/2.cr2"))))
    let all = await PhotoLibrary.photos(in: .all)
    #expect(all.first { $0.id == opened }?.folder == all.first { $0.id == added }?.folder)
  }

  // opening a file takes its folder's path as given: the library can have one
  // folder twice. a photo added goes to the one with the real path
  @Test func ofAFolderTheLibraryHasTwiceTheRealPathIsTaken() async throws {
    _ = try raw("one/both/1.cr2")
    try FileManager.default.createSymbolicLink(atPath: root.path + "/another", withDestinationPath: root.path + "/one")
    let byLink = try #require(Fixture.engine.open(path: root.path + "/another/both/1.cr2")).libraryID
    let byPath = try #require(Fixture.engine.open(path: try raw("one/both/2.cr2"))).libraryID
    let added = try #require(id(PhotoLibrary.add(try raw("one/both/3.cr2"))))
    let folders = await Dictionary(uniqueKeysWithValues: PhotoLibrary.photos(in: .all).map { ($0.id, $0.folder) })
    #expect(folders[byLink] != folders[byPath] && folders[added] == folders[byPath])
  }

  @Test func whatIsNoPhotoLeavesNothingInTheLibrary() async throws {
    let photos = await PhotoLibrary.photos(in: .all).count
    let bad = [makeFile(root.appending(path: "bad/noise.arw"), String(repeating: "not a photo ", count: 999)),
               makeFile(root.appending(path: "bad/text.jpg"), "hello"), makeFile(root.appending(path: "bad/empty.cr2"), ""),
               makeFile(root.appending(path: "bad/notes.txt"))]
    for file in bad { #expect(PhotoLibrary.add(file.path) == .failed("It can’t be read as a photo."), "\(file.path)") }
    #expect(PhotoLibrary.add(root.path + "/none.jpg") == .failed("It is no longer there."))
    let locked = try raw("locked.cr2")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
    #expect(PhotoLibrary.add(locked) == .failed("You don’t have permission to read it."))
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked)
    // the next takes the number a failed one had
    let photo = try #require(id(PhotoLibrary.add(locked)))
    #expect(PhotoMarks.read(image: photo) == PhotoMarks() && Fixture.engine.open(photo: photo) != nil)
    #expect(await !PhotoLibrary.folders().contains { $0.path.hasSuffix("/bad") })
    // other suites add theirs meanwhile
    #expect(await PhotoLibrary.photos(in: .all).count > photos)
  }

  @Test func openingWhatIsNoPhotoLeavesNothingInTheLibrary() async throws {
    let noise = makeFile(root.appending(path: "opened/noise.arw"), String(repeating: "not a photo ", count: 999)).path
    // one that starts as a photo does
    let cut = root.path + "/cut/1.cr2"
    try FileManager.default.createDirectory(atPath: root.path + "/cut", withIntermediateDirectories: true)
    try Data(contentsOf: URL(filePath: Fixture.raw)).prefix(100_000).write(to: URL(filePath: cut))
    for path in [noise, cut] {
      #expect(Fixture.engine.open(path: path) == nil, "\(path)")
      #expect(!FileManager.default.fileExists(atPath: path + ".xmp"))
    }
    #expect(await !PhotoLibrary.folders().contains { $0.path.hasSuffix("/opened") || $0.path.hasSuffix("/cut") })
    // the folder stays for the photos it has, and so does a photo whose file broke later
    let good = try raw("cut/2.cr2")
    let photo = try #require(id(PhotoLibrary.add(good)))
    #expect(Fixture.engine.open(path: cut) == nil)
    #expect(await PhotoLibrary.photos(in: .all).first { $0.id == photo } != nil)
    Fixture.engine.forget(photo: photo)
    try Data("broken".utf8).write(to: URL(filePath: good))
    #expect(Fixture.engine.open(path: good) == nil)
    #expect(await PhotoLibrary.photos(in: .all).first { $0.id == photo } != nil)
  }

  @Test func aLibraryThatCannotBeWrittenSaysSo() throws {
    // not of a kind exiv2 knows, and it would be a photo
    let pixels = [Float](repeating: 0.25, count: 32 * 24 * 3)
    let file = root.appending(path: "full-\(UUID().uuidString).pfm")
    try (Data("PF\n32 24\n-1.0\n".utf8) + pixels.withUnsafeBytes { Data($0) }).write(to: file)
    // neither its folder nor, in one the library has, the photo
    let folder = file.deletingLastPathComponent()
    for trigger in ["INSERT ON main.film_rolls WHEN NEW.folder LIKE", "UPDATE ON main.film_rolls WHEN OLD.folder LIKE"] {
      #expect(dte_library_exec("""
        CREATE TEMP TRIGGER full BEFORE \(trigger) '%\(folder.lastPathComponent)'
        BEGIN SELECT RAISE(ABORT, 'full'); END
        """) == 0)
      let failed = PhotoLibrary.add(file.path)
      #expect(Fixture.engine.open(path: file.path) == nil)
      #expect(dte_library_exec("DROP TRIGGER temp.full") == 0)
      guard case .failed(let why) = failed else { Issue.record("\(failed)"); return }
      #expect(why != "It can’t be read as a photo.", "\(trigger)")
      let other = folder.appending(path: "other.cr2")
      if !FileManager.default.fileExists(atPath: other.path) {
        try FileManager.default.moveItem(atPath: Fixture.raw, toPath: other.path)
        #expect(id(PhotoLibrary.add(other.path)) != nil)
      }
    }
    #expect(id(PhotoLibrary.add(file.path)) != nil)
  }

  // darktable groups a.arw with a.jpg, with the raw as the group's leader
  @Test func aFileThatIsNoPhotoLeavesTheOneBesideItAlone() throws {
    let jpeg = Fixture.scratch.appending(path: "beside-\(UUID().uuidString)/a.jpg")
    try FileManager.default.createDirectory(at: jpeg.deletingLastPathComponent(), withIntermediateDirectories: true)
    let context = try #require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let to = try #require(CGImageDestinationCreateWithURL(jpeg as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(to, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(to))
    let photo = try #require(id(PhotoLibrary.add(jpeg.path)))
    let noise = makeFile(jpeg.deletingPathExtension().appendingPathExtension("arw"), String(repeating: "not a photo ", count: 999))
    #expect(PhotoLibrary.add(noise.path) == .failed("It can’t be read as a photo."))
    // the next photo takes the number the file had
    _ = try #require(id(PhotoLibrary.add(try raw("next.cr2"))))
    // what is written with a star is the whole of it as remembered
    var marks = try #require(PhotoMarks.read(image: photo))
    marks.rate(3)
    #expect(marks.write(image: photo))
    // SQL that fails unless it is in its own group
    #expect(dte_library_exec("CREATE TEMP TABLE alone (yes CHECK (yes))") == 0)
    #expect(dte_library_exec("INSERT INTO alone SELECT group_id = id FROM main.images WHERE id = \(photo)") == 0)
    #expect(dte_library_exec("DROP TABLE temp.alone") == 0)
  }

  // a format exiv2 does not know: only decoding tells
  @Test func aPhotoWithoutMetadataIsOne() throws {
    let pixels = [Float](repeating: 0.25, count: 32 * 24 * 3)
    let file = root.appending(path: "1.pfm")
    try (Data("PF\n32 24\n-1.0\n".utf8) + pixels.withUnsafeBytes { Data($0) }).write(to: file)
    #expect(id(PhotoLibrary.add(file.path)) != nil)
  }

  @Test func anotherSaveMeanwhileIsKept() async throws {
    let edited = Fixture.raw
    let s = try #require(Fixture.engine.open(path: edited))
    let paths = try (0..<12).map { try raw("many/\($0).cr2") }
    async let added = Task.detached { paths.map { PhotoLibrary.add($0) } }.value
    for i in 0..<20 {
      #expect(s.set(op: "exposure", field: "exposure", value: Double(i) / 8))
      #expect(await Task.detached { s.save() }.value)
    }
    #expect(await added.compactMap(id).count == 12)
    #expect(FileManager.default.fileExists(atPath: edited + ".xmp"))
    #expect(try names().allSatisfy { !$0.hasSuffix(".xmp") })
    #expect(Fixture.engine.open(path: edited)?.get(op: "exposure", field: "exposure") == 2.375)
  }

  @Test func whenAPhotoWasTaken() throws {
    let path = Fixture.raw
    #expect(PhotoLibrary.captureTime(of: path)?.wholeMatch(of: /\d{4}:\d\d:\d\d \d\d:\d\d:\d\d/) != nil)
    #expect(PhotoLibrary.captureTime(of: makeFile(root.appending(path: "no.jpg")).path) == nil)
    #expect(PhotoLibrary.captureTime(of: root.path + "/none.jpg") == nil)
  }
}
