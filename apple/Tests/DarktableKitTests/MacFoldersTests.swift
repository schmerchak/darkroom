import CDTEngine
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import DarktableKit

private extension URL {
  func folder(_ name: String) -> URL {
    let url = appending(path: name)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
  var real: String { PhotoFiles.realPath(path)! }
}

/// folders of the tests' own: none of the user's is looked into
@Suite(.serialized) @MainActor
struct MacFoldersTests {
  let home = emptyFolder("home")

  func roots() -> MacRoots { .of(["DARKROOM_AUTOMATION": "x"], home: home.path) }

  @Test func aTestHasDrivesOfItsOwn() async {
    _ = home.folder("Volumes").folder("Card")
    #expect(roots().drives().map(\.name) == ["Card"])
    #expect(MacRoots.of([:], home: home.path).drivesIn == nil)
    // the user's own, whichever the library's is
    #expect(MacRoots.of([:], home: home.path).home == PhotoFiles.realPath("/Users/" + NSUserName()))
    let macs = MacFolders(roots())
    await macs.readDrives()
    #expect(macs.roots.map(\.kind) == [.home, .pictures, .drive])
    #expect(macs.roots.map(\.path) == [home.real, home.real + "/Pictures", home.real + "/Volumes/Card"])
  }

  @Test func onlyAFolderThatIsOpenedIsRead() async {
    let read = Mutex<[String]>([])
    let macs = MacFolders(roots()) { path in
      read.withLock { $0.append(path) }
      return [path + "/a", path + "/b"]
    }
    #expect(macs.roots.allSatisfy { $0.folders == nil } && read.withLock { $0 } == [])
    await macs.open(macs.roots[0])
    #expect(read.withLock { $0 } == [home.real])
    let a = macs.roots[0].folders![0]
    #expect(a.folders == nil && macs.rows.count == 4)
    await macs.open(a)
    #expect(read.withLock { $0 } == [home.real, home.real + "/a"] && macs.rows.count == 6)
    macs.close(macs.roots[0])
    #expect(macs.rows.count == 2)
    // what was open in it is so again
    await macs.open(macs.roots[0])
    #expect(macs.roots[0].folders![0] === a && macs.rows.count == 6)
  }

  @Test func theRowOfASource() async {
    let refused = home.real + "/b"
    let macs = MacFolders(roots()) { path throws(FolderTrouble) in
      if path == refused { throw .refused }
      return path.hasSuffix("/a") ? [] : [path + "/a", path + "/b"]
    }
    func row(_ folder: MacFolder) -> TreeRow<PhotoSource>? { macs.row(of: folder.source)?.tree }
    let top = macs.roots[0]
    #expect(row(top) == TreeRow(canOpen: true, isOpen: false, parent: nil, first: nil))
    await macs.open(top)
    let a = top.folders![0], b = top.folders![1]
    #expect(row(top) == TreeRow(canOpen: true, isOpen: true, parent: nil, first: a.source))
    await macs.open(a)
    await macs.open(b)
    // an empty one has no triangle, one that cannot be read keeps it
    #expect(row(a) == TreeRow(canOpen: false, isOpen: true, parent: top.source, first: nil))
    #expect(row(b) == TreeRow(canOpen: true, isOpen: true, parent: top.source, first: nil))
    #expect(macs.row(of: b.source)?.folder === b)
    macs.close(top)
    // not in sight, and no folder
    #expect(row(a) == nil && macs.row(of: .all) == nil)
  }

  @Test func noHiddenFoldersAndNoPackages() throws {
    for name in ["b", "A", ".hidden", "Photos Library.photoslibrary", "Some.app", "2024.12.24"] { _ = home.folder(name) }
    try Data().write(to: home.appending(path: "file"))
    try FileManager.default.createSymbolicLink(at: home.appending(path: "link"), withDestinationURL: home.appending(path: "b"))
    #expect(try FolderReading.folders(in: home.path).map { ($0 as NSString).lastPathComponent } == ["2024.12.24", "A", "b"])
  }

  @Test func aFolderThatCannotBeReadSaysSo() async throws {
    let closed = home.folder("closed")
    chmod(closed.path, 0)
    defer { chmod(closed.path, 0o700) }
    let macs = MacFolders(roots())
    await macs.open(macs.roots[0])
    let folder = try #require(macs.roots[0].folders?.first)
    await macs.open(folder)
    #expect(folder.trouble == .noPermission && folder.folders?.isEmpty == true)
    #expect(throws: FolderTrouble.missing) { try FolderReading.files(in: home.path + "/none") }
    // what macOS answers where the user did not allow it
    let refusal = CocoaError(.fileReadNoPermission, userInfo: [NSUnderlyingErrorKey: POSIXError(.EPERM)])
    #expect(FolderTrouble(refusal, path: home.path) == .refused)
    #expect(FolderTrouble.refused.message(for: "Documents").contains("System Settings"))
  }

  @Test func drivesComeAndGo() async {
    let volumes = home.folder("Volumes"), card = volumes.folder("Card").path
    let macs = MacFolders(roots())
    await macs.readDrives()
    let first = macs.roots[2]
    #expect(macs.hasDrive(of: first.path + "/DCIM") && macs.hasDrive(of: home.real))
    _ = volumes.folder("Backup")
    await macs.readDrives()
    #expect(macs.roots.map(\.name).suffix(2) == ["Backup", "Card"] && macs.roots[3] === first)
    try? FileManager.default.removeItem(atPath: card)
    await macs.readDrives()
    #expect(macs.roots.map(\.name).suffix(1) == ["Backup"] && !macs.hasDrive(of: first.path + "/DCIM"))
  }

  @Test func aDiskThatDoesNotAnswerHoldsUpOnlyItsOwn() async {
    let gate = DispatchSemaphore(value: 0), slow = home.real
    let macs = MacFolders(roots()) { path in
      if path == slow { gate.wait() }
      return []
    }
    let opening = Task { await macs.open(macs.roots[0]) }
    await macs.open(macs.roots[1])
    #expect(macs.roots[1].folders?.isEmpty == true && macs.roots[0].folders == nil)
    gate.signal()
    await opening.value
    #expect(macs.roots[0].folders?.isEmpty == true)
  }
}

@Suite(.serialized) @MainActor
struct BrowsedFolderTests {
  let trash = PhotoTrashTests()
  var folder: URL { trash.folder }

  func file(_ name: String, in to: URL? = nil) throws { try PhotoTrashTests.picture.write(to: (to ?? folder).appending(path: name)) }
  func contents() -> [String] { try! FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

  func photo(_ name: String, _ time: Double?, stars: Int = 0, id: Int = 1) -> LibraryPhoto {
    LibraryPhoto(id: id, folder: 1, name: name, version: 0, marks: PhotoMarks(stars: stars, flag: .none, labels: []), isEdited: false,
                 captured: time.map { Date(timeIntervalSince1970: $0) }, added: nil)
  }

  @Test func whatTheCameraWrote() async throws {
    #expect(FolderReading.date("2026:12:24 23:59:59", "25") == Date(timeIntervalSince1970: 1_798_156_799.25))
    #expect(FolderReading.date("0000:00:00 00:00:00") == nil && FolderReading.date("") == nil)
    #expect((1...8).map { Orientation(exif: $0).rawValue } == [0, 2, 3, 1, 4, 5, 7, 6] && Orientation(exif: 9) == .none)
    let url = try trash.raw("A.cr2")
    let read = FolderReading.read(try #require(try FolderReading.files(in: folder.path).first), in: folder.path)
    let id = try trash.add(url)
    // as the library has it
    let known = try #require(await PhotoLibrary.photos(in: .all).first { $0.id == id })
    let aspect = try #require(read.aspect)
    let apart = try #require(read.captured).timeIntervalSince(try #require(known.captured))
    #expect(abs(apart) < 0.0005)
    #expect(abs(aspect - (known.aspect ?? 0)) < 0.02)
  }

  @Test func theLibrarysOrder() async throws {
    let photos = [photo("b", 5, stars: 2, id: 1), photo("a", 5, id: 2), photo("C", nil, stars: 1, id: 3), photo("d", 1, id: -4)]
    func names(_ order: PhotoOrder) -> String { order.sorted(photos).map(\.name).joined() }
    #expect(names(PhotoOrder()) == "Cdab" && names(PhotoOrder(descending: true)) == "badC")
    #expect(names(PhotoOrder(key: .name)) == "Cabd" && names(PhotoOrder(key: .stars, descending: true)) == "bCda")
    // and as the engine sorts the same ones
    for name in ["B.jpg", "a.jpg", "C.jpg"] { _ = try trash.shot(name) }
    let path = try #require(PhotoFiles.realPath(folder.path))
    let source = try #require(await PhotoLibrary.folders().first { $0.path == path })
    for key in PhotoOrder.Key.allCases {
      for descending in [false, true] {
        let order = PhotoOrder(key: key, descending: descending), listed = await PhotoLibrary.photos(in: .folder(source.path), by: order)
        #expect(order.sorted(listed.reversed()) == listed)
      }
    }
  }

  @Test func onlyItsOwnPhotosAndNothingIsWritten() async throws {
    let sub = folder.appending(path: "sub")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try file("below.jpg", in: sub)
    let known = try trash.shot("known.jpg")
    #expect(PhotoMarks(stars: 3, flag: .none, labels: []).write(image: known))
    for name in ["b.jpg", ".hidden.jpg", "notes.txt"] { try file(name) }
    let before = contents(), path = try #require(PhotoFiles.realPath(folder.path))
    let files = BrowsedFiles.shared, browsed = BrowsedFolder()
    var told = 0
    browsed.onFiles = { told += 1 }
    browsed.show(path)
    await browsed.finished()
    #expect(told > 0 && browsed.trouble == nil)
    let source = PhotoSource.mac(path: path, root: path), listed = await PhotoLibrary.photos(in: source, by: PhotoOrder(key: .name))
    #expect(listed.map(\.name) == ["b.jpg", "known.jpg"] && listed[1].id == known && listed[1].marks.stars == 3)
    #expect(!listed[0].isInLibrary && listed[0].aspect == 1.5)
    let maker = LibraryThumbnails(store: ThumbnailStore(directory: folder.appending(path: "none"), limit: 1 << 20))
    #expect(maker.quick(photo: listed[0].id, size: 256)?.image != nil)
    #expect(contents() == before)
    let inLibrary = try #require(await PhotoLibrary.folders().first { $0.path == path })
    #expect(inLibrary.count == 1)
    // read again: the same photos, less what went and with what came
    try FileManager.default.removeItem(at: folder.appending(path: "b.jpg"))
    try file("c.jpg")
    browsed.show(path)
    await browsed.finished()
    #expect(await PhotoLibrary.photos(in: source, by: PhotoOrder(key: .name)).map(\.name) == ["c.jpg", "known.jpg"])
    // another folder's do not stay
    files.show(nil)
    #expect(await PhotoLibrary.photos(in: source).map(\.id) == [known])
  }

  @Test func aRefusalAndADriveThatGoes() async throws {
    let browsed = BrowsedFolder(files: BrowsedFiles())
    chmod(folder.path, 0)
    browsed.show(folder.path)
    await browsed.finished()
    #expect(browsed.trouble == .noPermission && !browsed.isReading)
    chmod(folder.path, 0o700)
    browsed.show(folder.path)
    await browsed.finished()
    #expect(browsed.trouble == nil)
    browsed.lostDisk()
    #expect(browsed.trouble == .offline)
    browsed.leave()
    #expect(browsed.trouble == nil && browsed.path == nil)
  }

  @Test func theyComeIntoTheLibraryAsTheyAreUsed() async throws {
    try file("a.jpg")
    try file("b.jpg")
    let files = BrowsedFiles(), a = files.id(of: folder.path + "/a.jpg"), b = files.id(of: folder.path + "/b.jpg"), gone = files.id(of: folder.path + "/gone.jpg")
    let admission = PhotoAdmission(files: files)
    var log: [String] = [], admitted: [Int: PhotoAdmission.Admitted] = [:], ids: [[Int]] = []
    admission.onAdded = { admitted = $0; log.append("added \($0.count)") }
    admission.onFailed = { log.append("failed \($0.map(\.name))") }
    admission([5]) { #expect($0 == [5]); log.append("at once") }
    admission([a, gone, 5]) { ids.append($0); log.append("one") }
    // asked for again before it was there, and one no longer wanted
    admission([a]) { ids.append($0); log.append("two") }
    admission([b], isWanted: { false }) { _ in log.append("not wanted") }
    #expect(admission.isRunning)
    await admission.finished()
    #expect(log == ["at once", "added 1", "one", "failed [\"gone.jpg\"]", "added 1", "two"])
    let photo = try #require(admitted[a]?.photo)
    #expect(ids == [[photo, 5], [photo]] && PhotoLibrary.path(of: photo)?.hasSuffix("/a.jpg") == true)
    #expect(contents() == ["a.jpg", "b.jpg"])
    // what was selected is, by its new id
    var selection = PhotoSelection()
    selection.select([b, a])
    selection.follow(admitted)
    #expect(selection.photos == [b, photo] && selection.current == b)
  }

  @Test func marksGivenToOneThatIsNotInTheLibrary() async throws {
    try file("a.jpg")
    let known = try trash.shot("b.jpg")
    let files = BrowsedFiles(), a = files.id(of: folder.path + "/a.jpg"), admission = PhotoAdmission(files: files), marks = CurrentMarks()
    let undo = UndoManager()
    undo.groupsByEvent = false
    undo.beginUndoGrouping()
    marks.undoManager = undo
    marks.admit = { admission($0, then: $1) }
    var id = 0
    admission.onAdded = {
      id = $0[a]?.photo ?? 0
      marks.admitted($0)
    }
    marks.show(PhotoMarks(), of: a)
    marks.others = [a, known]
    marks.rate(4)
    marks.set(.pick)
    // the user goes on to another
    marks.show(PhotoMarks(), of: nil)
    await admission.finished()
    await marks.flushed()
    undo.endUndoGrouping()
    let given = PhotoMarks(stars: 4, flag: .pick, labels: [])
    #expect(id > 0 && PhotoMarks.read(image: id) == given && PhotoMarks.read(image: known) == given)
    undo.undo()
    await marks.flushed()
    // it stays in the library
    #expect(PhotoMarks.read(image: id) == PhotoMarks() && PhotoMarks.read(image: known) == PhotoMarks())
  }

  @Test func aListOnItsWayDoesNotTakeThemOutAgain() async {
    let gate = AsyncStream<Void>.makeStream(), reads = Mutex(0)
    let old = photo("a", 1, id: -1), new = photo("a", 1, stars: 2, id: 7)
    let reader = LibraryBrowser.Reader(folders: { [] }, states: { _ in [:] }, photos: { _, _ in
      let n = reads.withLock { $0 += 1; return $0 }
      if n == 2 { for await _ in gate.stream { break } }
      return n < 3 ? [old] : [new]
    }, counts: { _ in [:] })
    let library = LibraryBrowser(reader: reader, defaults: UserDefaults(suiteName: "mac-\(UUID())")!)
    let source = PhotoSource.mac(path: "/x", root: "/x")
    await library.choose(source)
    let slow = Task { await library.filesChanged() }
    while reads.withLock({ $0 }) < 2 { await Task.yield() }
    library.admitted([-1: .init(photo: 7, folder: 1, marks: new.marks)])
    #expect(library.list.photos.map(\.id) == [7] && library.list.photos[0].marks.stars == 2)
    gate.continuation.yield()
    await slow.value
    #expect(library.list.photos.map(\.id) == [7])
    await library.filesChanged()
    #expect(library.list.photos.map(\.id) == [7])
  }
}
