import CDTEngine
import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import DarktableKit

/// photos on their way to the Trash and back: the files, and what the library
/// has. each test's Trash is a folder of its own
@Suite(.serialized) @MainActor
struct PhotoTrashTests {
  let folder = emptyFolder("photos"), bin = emptyFolder("bin")
  var trash: TrashCan { .folder(bin) }

  init() { _ = Fixture.engine }

  static let picture: Data = {
    let c = CGContext(data: nil, width: 48, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let data = NSMutableData()
    let to = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(to, c.makeImage()!, nil)
    CGImageDestinationFinalize(to)
    return data as Data
  }()

  /// a small photo, in the library
  func shot(_ name: String, in folder: URL? = nil) throws -> Int {
    let url = (folder ?? self.folder).appending(path: name)
    try Self.picture.write(to: url)
    return try add(url)
  }
  func add(_ url: URL) throws -> Int {
    guard case .added(let photo, _) = PhotoLibrary.add(url.path) else { throw EngineError(description: "\(url) was not added") }
    return photo
  }
  func raw(_ name: String) throws -> URL {
    let url = folder.appending(path: name)
    try FileManager.default.copyItem(at: Fixture.repo.appending(path: "src/tests/integration/images/mire1.cr2"), to: url)
    return url
  }

  func rows(_ photo: Int) -> String {
    let text = dte_test_rows(Int32(photo))
    defer { dte_free(text) }
    return String(cString: text!)
  }
  func marks(_ stars: Int, _ flag: PhotoFlag = .none, _ labels: Set<ColorLabel> = []) -> PhotoMarks { PhotoMarks(stars: stars, flag: flag, labels: labels) }
  /// the files of a folder and what is in them
  func files(_ url: URL) -> [String: Data] {
    var all: [String: Data] = [:]
    for name in try! FileManager.default.contentsOfDirectory(atPath: url.path) where name != ".DS_Store" { all[name] = try! Data(contentsOf: url.appending(path: name)) }
    return all
  }
  func names(_ url: URL) -> [String] { files(url).keys.sorted() }
  func out(_ photo: Int, to: TrashCan? = nil) throws -> RemovedPhoto { try #require(try PhotoRemoval.takeOut(photo, to: to ?? trash)) }
  func reason(_ work: () throws(RemovalProblem) -> Void) -> String? {
    do { try work(); return nil } catch { return error.reason }
  }
  func refused(_ photo: Int, to trash: TrashCan?) -> String? { reason { () throws(RemovalProblem) in _ = try PhotoRemoval.takeOut(photo, to: trash) } }
  func stays(_ removed: RemovedPhoto) -> String? { reason { () throws(RemovalProblem) in _ = try PhotoRemoval.putBack(removed) } }

  // MARK: there and back

  @Test func allOfAPhotoComesBack() async throws {
    let url = try raw("A.cr2")
    let first = try add(url)
    var session: EditSession? = Fixture.engine.open(photo: first)
    session!.set(op: "exposure", field: "exposure", value: 1.25)
    _ = session!.render()
    #expect(session!.write(.text(.title, "Dunes")) && session!.write(.tag("places|coast", attached: true)))
    #expect(session!.save())
    session = nil
    #expect(marks(3, .reject, [.red, .blue]).write(image: first))
    // a second version, as darktable has them
    let other = folder.appending(path: "B.cr2")
    try FileManager.default.copyItem(at: url, to: other)
    try FileManager.default.copyItem(atPath: url.path + ".xmp", toPath: other.path + ".xmp")
    try FileManager.default.copyItem(atPath: url.path + ".xmp", toPath: folder.path + "/B_02.cr2.xmp")
    makeFile(folder.appending(path: "B.cr2.dtdata"), "mask")
    makeFile(folder.appending(path: "B_02.cr2.dtdata"), "mask 2")
    // of a version the library does not have, and not of this photo
    makeFile(folder.appending(path: "B_7.cr2.xmp"), "left")
    for name in ["B.xmp", "B.cr2.txt", "B_x.cr2.xmp", "BB.cr2.xmp"] { makeFile(folder.appending(path: name), "<x/>") }
    _ = try? add(other)
    let list = await PhotoLibrary.photos(in: .all).filter { $0.name == "B.cr2" }
    try #require(list.count >= 2)
    #expect(marks(4, .pick, [.green]).write(image: list[0].id) && marks(2, .reject).write(image: list[1].id))
    let order = await PhotoLibrary.photos(in: .all).map(\.id)
    let before = list.map { rows($0.id) }, there = files(folder)
    #expect(before.allSatisfy { $0.contains("history ") && $0.contains("tagged_images") && $0.contains("meta_data") })

    // either version stands for the file
    let removed = try out(list[1].id)
    #expect(removed.photos == list.map(\.id).sorted())
    #expect(list.allSatisfy { rows($0.id).isEmpty })
    #expect(names(folder) == ["A.cr2", "A.cr2.xmp", "B.cr2.txt", "B.xmp", "BB.cr2.xmp", "B_x.cr2.xmp"])
    #expect(names(bin) == ["B.cr2", "B.cr2.dtdata", "B.cr2.xmp", "B_02.cr2.dtdata", "B_02.cr2.xmp", "B_7.cr2.xmp"])
    // the raw goes last
    #expect(removed.files.last?.from == other.path)
    #expect(await PhotoLibrary.photos(in: .all).allSatisfy { $0.name != "B.cr2" })
    #expect(try PhotoRemoval.takeOut(list[0].id, to: trash) == nil)

    #expect(try PhotoRemoval.putBack(removed) == nil)
    #expect(list.map { rows($0.id) } == before)
    #expect(files(folder) == there && names(bin).isEmpty)
    #expect(await PhotoLibrary.photos(in: .all).map(\.id).filter(order.contains) == order)
    let again = try #require(Fixture.engine.open(photo: list[0].id))
    #expect(again.get(op: "exposure", field: "exposure") == 1.25)
    #expect(PhotoMarks.read(image: list[1].id) == marks(2, .reject))
  }

  // the app has ended: what is left is the Trash, and the Finder
  @Test func putBackInTheFinderAndAddedAgainItHasItsEdits() throws {
    let url = try raw("A.cr2"), photo = try add(url)
    var session: EditSession? = Fixture.engine.open(photo: photo)
    session!.set(op: "exposure", field: "exposure", value: -0.75)
    #expect(session!.save())
    #expect(session!.write(.text(.title, "Dunes")) && session!.write(.tag("places|coast", attached: true)))
    session = nil
    #expect(marks(4, .pick, [.yellow]).write(image: photo))
    let removed = try out(photo)
    for file in removed.files { try FileManager.default.moveItem(atPath: file.to, toPath: file.from) }
    let again = try add(url)
    #expect(again != photo && PhotoMarks.read(image: again) == marks(4, .pick, [.yellow]))
    session = Fixture.engine.open(photo: again)
    #expect(session!.get(op: "exposure", field: "exposure") == -0.75)
    let info = session!.photoInfo(path: url.path)
    #expect(info[.title] == "Dunes" && info.tags.contains("places|coast"))
    session = nil
    // undo then does not add it twice
    #expect(stays(removed) == "It’s in the library again already.")
    #expect(rows(photo).isEmpty && !rows(again).isEmpty)
  }

  @Test func whatNoSidecarHasIsWrittenFirst() throws {
    let photo = try shot("A.jpg")
    #expect(names(folder) == ["A.jpg"])
    // the library alone has it, as after a full disk
    #expect(dte_library_exec("UPDATE main.images SET flags = (flags & ~7) | 5 WHERE id = \(photo)") == 0)
    _ = try out(photo)
    #expect(names(bin) == ["A.jpg", "A.jpg.xmp"])
    #expect(String(decoding: files(bin)["A.jpg.xmp"]!, as: UTF8.self).contains("Rating=\"5\""))
    // and one with nothing to tell gets none
    let plain = try shot("B.jpg")
    _ = try out(plain)
    #expect(names(bin) == ["A.jpg", "A.jpg.xmp", "B.jpg"])
  }

  // nothing of the library's is lost by it: there is nothing
  @Test func anotherApplicationsSidecarOfAPhotoWithoutEditsStaysAsItIs() throws {
    let photo = try shot("A.jpg")
    #expect(marks(2).write(image: photo) && marks(0).write(image: photo))
    let sidecar = folder.appending(path: "A.jpg.xmp")
    try Data((String(decoding: files(folder)["A.jpg.xmp"]!, as: UTF8.self) + "\n<!-- theirs -->\n").utf8).write(to: sidecar)
    try FileManager.default.setAttributes([.modificationDate: Date.now + 100], ofItemAtPath: sidecar.path)
    let theirs = files(folder)["A.jpg.xmp"]
    let removed = try out(photo)
    #expect(files(bin)["A.jpg.xmp"] == theirs)
    #expect(try PhotoRemoval.putBack(removed) == nil)
    #expect(files(folder)["A.jpg.xmp"] == theirs)
  }

  // another application wrote the sidecar anew, without what was ours in it
  @Test func whereTheSidecarIsAnothersBothAreKept() throws {
    let url = folder.appending(path: "A.jpg"), sidecar = folder.appending(path: "A.jpg.xmp")
    let ours = marks(4, .pick, [.red]), photo = try shot("A.jpg")
    #expect(ours.write(image: photo))
    try Data(Self.theirs.utf8).write(to: sidecar)
    try FileManager.default.setAttributes([.modificationDate: Date.now - 1000], ofItemAtPath: sidecar.path)
    let before = rows(photo), there = files(folder)
    for trash in [trash, nil] {
      let removed = try #require(try PhotoRemoval.takeOut(photo, to: trash))
      let kept = files(trash == nil ? folder : bin)
      #expect(kept.keys.sorted() == ["A.jpg", "A.jpg.other.xmp", "A.jpg.xmp"])
      #expect(kept["A.jpg.other.xmp"] == there["A.jpg.xmp"])
      // what else theirs says is in ours too
      #expect(String(decoding: kept["A.jpg.xmp"]!, as: UTF8.self).contains("Lisbon"))
      #expect(stays(removed) == nil)
      #expect(rows(photo) == before && files(folder) == there && names(bin).isEmpty)
    }
    // one that did not go is as it was
    #expect(refused(photo, to: TrashCan { $0 }) == "It couldn’t be moved to the Trash.")
    #expect(rows(photo) == before && files(folder) == there)
    dte_test_fail_commits(1)
    #expect(refused(photo, to: trash) == "The library could not be written.")
    dte_test_fail_commits(0)
    #expect(rows(photo) == before && files(folder) == there && names(bin).isEmpty)
    // without theirs in the Trash any more, that is told
    var removed = try out(photo)
    try FileManager.default.removeItem(at: bin.appending(path: "A.jpg.other.xmp"))
    #expect(try PhotoRemoval.putBack(removed)?.reason == "It’s no longer in the Trash.")
    #expect(names(folder) == ["A.jpg", "A.jpg.xmp"] && rows(photo) == before)

    // put back in the Finder and added again it has our edits
    removed = try out(photo)
    for file in removed.files { try FileManager.default.moveItem(atPath: file.to, toPath: file.from) }
    #expect(PhotoMarks.read(image: try add(url)) == ours)
  }
  // copied by a backup or a cloud service: another time, and all that is ours
  @Test func aSidecarThatOnlyLooksChangedIsNotKeptTwice() throws {
    let photo = try shot("A.jpg")
    #expect(marks(4).write(image: photo))
    try FileManager.default.setAttributes([.modificationDate: Date.now + 100], ofItemAtPath: folder.path + "/A.jpg.xmp")
    let before = rows(photo), there = files(folder), removed = try out(photo)
    #expect(files(bin) == there && stays(removed) == nil && rows(photo) == before && files(folder) == there)
  }
  static let theirs = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
    <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" xmp:Rating="1" photoshop:City="Lisbon"/>
    </rdf:RDF></x:xmpmeta>
    """

  // MARK: what goes wrong on the way out

  @Test func aRefusedMoveLeavesAllOfIt() throws {
    let photo = try shot("A.jpg")
    #expect(marks(3).write(image: photo))
    let before = rows(photo), there = files(folder)
    let bin = bin
    // the sidecar goes, the photo does not
    let half = TrashCan { url in
      if url.pathExtension == "jpg" { throw CocoaError(.featureUnsupported) }
      return try TrashCan.folder(bin).put(url)
    }
    #expect(refused(photo, to: half) == "Its disk has no Trash.")
    #expect(files(folder) == there && names(bin).isEmpty && rows(photo) == before)
    // one that says it did, and did not
    #expect(refused(photo, to: TrashCan { $0 }) == "It couldn’t be moved to the Trash.")
    #expect(files(folder) == there && rows(photo) == before)
  }

  // SQLite takes a transaction back by itself then, and looks as if it had
  // committed it
  @Test func aLibraryThatCannotBeWrittenKeepsItsPhotos() throws {
    let photo = try shot("A.jpg")
    #expect(marks(4, .pick, [.red]).write(image: photo))
    let before = rows(photo), there = files(folder)
    dte_test_fail_commits(1)
    defer { dte_test_fail_commits(0) }
    for trash in [trash, nil] {
      #expect(refused(photo, to: trash) == "The library could not be written.")
      #expect(rows(photo) == before && files(folder) == there && names(bin).isEmpty)
    }
    dte_test_fail_commits(0)
    let removed = try out(photo), gone = files(bin)
    dte_test_fail_commits(1)
    for _ in 0..<2 {
      #expect(stays(removed) == "The library could not be written.")
      #expect(rows(photo).isEmpty && names(folder).isEmpty && files(bin) == gone)
    }
    dte_test_fail_commits(0)
    #expect(stays(removed) == nil)
    #expect(rows(photo) == before && files(folder) == there && names(bin).isEmpty)
  }

  @Test func whatWasNotWrittenIsNotSaidToBe() throws {
    let photo = try shot("A.jpg")
    #expect(marks(2).write(image: photo))
    let session = try #require(Fixture.engine.open(photo: photo))
    #expect(session.write(.text(.title, "Dunes")) && session.save())
    let before = rows(photo), there = files(folder)
    session.set(op: "exposure", field: "exposure", value: 1.25)
    let new = folder.appending(path: "B.jpg")
    try Self.picture.write(to: new)
    dte_test_fail_commits(1)
    defer { dte_test_fail_commits(0) }
    #expect(!marks(5, .pick, [.blue]).write(image: photo))
    #expect(!session.write(.text(.title, "Sea")) && !session.write(.tag("coast", attached: true)) && !session.save())
    #expect(throws: EngineError.self) { try add(new) }
    #expect(rows(photo) == before && files(folder).filter { $0.key != "B.jpg" } == there)
    dte_test_fail_commits(0)
    // nor does what is remembered of it get there later
    #expect(PhotoMarks.read(image: photo) == marks(2))
    #expect(session.save() && session.write(.tag("coast", attached: true)))
    #expect(PhotoMarks.read(image: photo) == marks(2) && session.photoInfo(path: new.path)[.title] == "Dunes")
    #expect(try add(new) > 0)
  }

  @Test func aClosedFolderKeepsItsPhotos() throws {
    let photo = try shot("A.jpg"), rated = try shot("B.jpg")
    let before = rows(photo)
    #expect(dte_library_exec("UPDATE main.images SET flags = (flags & ~7) | 5 WHERE id = \(rated)") == 0)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
    #expect(refused(photo, to: trash) == "You don’t have permission to move it.")
    let unsaved = "Its edits couldn’t be saved beside it. To keep them, make sure you can write to its folder."
    #expect(rows(photo) == before && names(folder) == ["A.jpg", "B.jpg"])
    // not even its edits can be saved
    #expect(refused(rated, to: trash) == unsaved)
    #expect(refused(rated, to: nil) == unsaved)
    #expect(!rows(rated).isEmpty)
  }

  // deleted in the Finder: either command clears it from the library
  @Test func onesWhoseFilesWereDeletedGo() throws {
    for to in [trash, nil] {
      let photo = try shot("A.jpg")
      #expect(marks(4).write(image: photo))
      for name in ["A.jpg", "A.jpg.xmp"] { try FileManager.default.removeItem(at: folder.appending(path: name)) }
      let before = rows(photo)
      let removed = try #require(try PhotoRemoval.takeOut(photo, to: to))
      #expect(rows(photo).isEmpty && removed.files.isEmpty && names(bin).isEmpty)
      // undo has its edits
      #expect(try PhotoRemoval.putBack(removed) == nil)
      #expect(rows(photo) == before)
      #expect(try PhotoRemoval.takeOut(photo, to: to) != nil)
    }
  }

  @Test func aFileOnADiskThatIsNotThereStays() throws {
    let away = try shot("B.jpg")
    let disk = "/Volumes/none-\(UUID().uuidString)/photos"
    #expect(dte_library_exec("UPDATE main.film_rolls SET folder = '\(disk)' WHERE folder = '\(folder.path)'") == 0)
    #expect(refused(away, to: trash) == "Its disk isn’t connected.")
    #expect(!rows(away).isEmpty)
    // out of the library it goes, and comes back
    let removed = try #require(try PhotoRemoval.takeOut(away, to: nil))
    #expect(rows(away).isEmpty && removed.files.isEmpty)
    #expect(try PhotoRemoval.putBack(removed) == nil)
    #expect(!rows(away).isEmpty)
    // but not with marks given meanwhile, which only the library has
    #expect(!marks(5).write(image: away) && PhotoMarks.read(image: away) == marks(5))
    #expect(refused(away, to: nil) == "Its disk isn’t connected, and only the library has its latest edits. To keep them, connect the disk first.")
    // its sidecar was written last, and has them
    #expect(dte_library_exec("UPDATE main.images SET write_timestamp = 1700000000 WHERE id = \(away)") == 0)
    #expect(try PhotoRemoval.takeOut(away, to: nil) != nil)
  }

  // both deleted, and the photo put back by hand after an undo
  @Test func editsOfAPhotoThatWasGoneAreWrittenOnceItIsThere() throws {
    let photo = try shot("A.jpg")
    #expect(marks(4).write(image: photo))
    for name in ["A.jpg", "A.jpg.xmp"] { try FileManager.default.removeItem(at: folder.appending(path: name)) }
    let before = rows(photo)
    let removed = try #require(try PhotoRemoval.takeOut(photo, to: nil))
    #expect(rows(photo).isEmpty && stays(removed) == nil && rows(photo) == before && names(folder).isEmpty)
    try Self.picture.write(to: folder.appending(path: "A.jpg"))
    #expect(try PhotoRemoval.takeOut(photo, to: nil) != nil)
    #expect(names(folder) == ["A.jpg", "A.jpg.xmp"])
  }

  @Test func oneThatAnotherShowsStays() throws {
    let photo = try shot("A.jpg"), other = try shot("B.jpg")
    #expect(dte_library_exec("INSERT INTO main.overlay (imgid, overlay_id) VALUES (\(other), \(photo))") == 0)
    #expect(refused(photo, to: trash) == "Another photo uses it as an overlay.")
    #expect(try out(other).photos == [other])
    #expect(try out(photo).photos == [photo])
  }

  // MARK: whose files

  @Test func onlyItsOwnFilesGo() throws {
    let raw = try shot("IMG_1.jpg"), other = try shot("IMG_1.jpeg"), later = try shot("IMG_1_01.jpg"), ten = try shot("IMG_10.jpg")
    for p in [raw, other, later, ten] { #expect(marks(1).write(image: p)) }
    let removed = try out(raw)
    #expect(names(bin) == ["IMG_1.jpg", "IMG_1.jpg.xmp"])
    #expect(names(folder) == ["IMG_10.jpg", "IMG_10.jpg.xmp", "IMG_1.jpeg", "IMG_1.jpeg.xmp", "IMG_1_01.jpg", "IMG_1_01.jpg.xmp"].sorted())
    #expect(try PhotoRemoval.putBack(removed) == nil)
    _ = try out(later)
    #expect(names(bin) == ["IMG_1_01.jpg", "IMG_1_01.jpg.xmp"])
    #expect(names(folder).contains("IMG_1.jpg.xmp"))
  }

  // as the disk has them: with another case or Unicode form it is the same file
  @Test func aNameIsWhatTheDiskTakesItFor() throws {
    let photo = try shot("CAFÉ.JPG"), twin = photo + 4_000_000
    #expect(marks(2).write(image: photo))
    try FileManager.default.moveItem(atPath: folder.path + "/CAFÉ.JPG.xmp", toPath: folder.path + "/cafe\u{301}.jpg.xmp")
    makeFile(folder.appending(path: "cafe\u{301}_7.jpg.dtdata"), "left")
    #expect(dte_library_exec("""
      INSERT INTO main.images (id, group_id, film_id, filename, version, flags) SELECT \(twin), \(twin), film_id, 'cafe\u{301}.jpg', 0, 0 FROM main.images WHERE id = \(photo)
      """) == 0)
    let before = [photo, twin].map(rows), there = files(folder)
    let removed = try out(photo)
    #expect(removed.photos == [photo, twin] && names(folder).isEmpty && names(bin).count == 3)
    #expect(stays(removed) == nil)
    #expect([photo, twin].map(rows) == before && files(folder) == there)
    // removed with the file gone, too
    try FileManager.default.removeItem(at: folder.appending(path: "CAFÉ.JPG"))
    #expect(try PhotoRemoval.takeOut(photo, to: nil)?.photos == [photo, twin])
  }

  @Test func aSidecarOfAMissingPhotoIsStillItsOwn() throws {
    let photo = try shot("DSC.jpg"), missing = try shot("DSC_0001.jpg")
    #expect(marks(1).write(image: photo) && marks(5).write(image: missing))
    try FileManager.default.removeItem(at: folder.appending(path: "DSC_0001.jpg"))
    let removed = try out(photo)
    #expect(removed.files.count == 2 && names(folder) == ["DSC_0001.jpg.xmp"])
  }

  // the second version of the one and the first of the other are in one file
  @Test func aSidecarOfTwoPhotosStays() throws {
    let one = try shot("IMG_1.jpg"), two = try shot("IMG_1_01.jpg")
    #expect(dte_library_exec("UPDATE main.images SET version = 1 WHERE id = \(one)") == 0)
    #expect(marks(1).write(image: two))
    let there = files(folder)
    for photo in [one, two] { #expect(refused(photo, to: trash) == "One of its sidecar files may belong to another photo.") }
    #expect(files(folder) == there && !rows(one).isEmpty && !rows(two).isEmpty)
  }

  @Test func aNameTakenInTheTrash() throws {
    makeFile(bin.appending(path: "A.jpg"), "older")
    makeFile(bin.appending(path: "A.jpg.xmp"), "older")
    let photo = try shot("A.jpg")
    #expect(marks(3).write(image: photo))
    let there = files(folder)
    let removed = try out(photo)
    #expect(names(bin).count == 4)
    #expect(try PhotoRemoval.putBack(removed) == nil)
    #expect(files(folder) == there && names(bin) == ["A.jpg", "A.jpg.xmp"])
  }

  @Test func aFolderTheLibraryHasByTwoPaths() throws {
    let photo = try shot("A.jpg")
    let link = Fixture.scratch.appending(path: "link-\(UUID().uuidString)")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    let twin = photo + 1_000_000
    #expect(dte_library_exec("""
      INSERT INTO main.film_rolls (id, folder) VALUES (\(twin), '\(link.path)');
      INSERT INTO main.images (id, group_id, film_id, filename, version, flags) VALUES (\(twin), \(twin), \(twin), 'A.jpg', 0, 0);
      """) == 0)
    let before = [photo, twin].map(rows)
    let removed = try out(photo)
    #expect(removed.photos == [photo, twin] && rows(photo).isEmpty && rows(twin).isEmpty && names(folder).isEmpty)
    #expect(try PhotoRemoval.putBack(removed) == nil)
    #expect([photo, twin].map(rows) == before && names(folder) == ["A.jpg"])
  }

  @Test func ofALinkOnlyTheLinkGoes() throws {
    let photo = try shot("A.jpg"), other = emptyFolder("links")
    try FileManager.default.linkItem(at: folder.appending(path: "A.jpg"), to: other.appending(path: "A.jpg"))
    let hard = try add(other.appending(path: "A.jpg"))
    #expect(hard != photo)
    let removed = try out(hard)
    #expect(removed.photos == [hard] && names(folder) == ["A.jpg"] && names(other).isEmpty && !rows(photo).isEmpty)
    #expect(try PhotoRemoval.putBack(removed) == nil)
    // the library takes a file by its real path: such a one is from darktable
    try FileManager.default.createSymbolicLink(at: other.appending(path: "S.jpg"), withDestinationURL: folder.appending(path: "A.jpg"))
    let soft = photo + 2_000_000
    #expect(dte_library_exec("""
      INSERT INTO main.images (id, group_id, film_id, filename, version, flags) SELECT \(soft), \(soft), film_id, 'S.jpg', 0, 0 FROM main.images WHERE id = \(hard)
      """) == 0)
    let link = try out(soft)
    #expect(link.photos == [soft] && names(folder) == ["A.jpg"] && !rows(photo).isEmpty)
    #expect(try PhotoRemoval.putBack(link) == nil)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: other.path + "/S.jpg") == folder.path + "/A.jpg")
  }

  // MARK: what goes wrong on the way back

  @Test func whatIsNotInTheTrashAnyMoreIsTold() throws {
    let photo = try shot("A.jpg")
    #expect(marks(4).write(image: photo))
    makeFile(folder.appending(path: "A.jpg.dtdata"), "mask")
    let before = rows(photo)
    var removed = try out(photo)
    // the sidecar is written anew; a mask cannot be
    for name in ["A.jpg.xmp", "A.jpg.dtdata"] { try FileManager.default.removeItem(at: bin.appending(path: name)) }
    #expect(try PhotoRemoval.putBack(removed) == FileFailure(path: folder.path + "/A.jpg.dtdata", reason: "It’s no longer in the Trash."))
    #expect(names(folder) == ["A.jpg", "A.jpg.xmp"] && !rows(photo).isEmpty)
    #expect(before.split(separator: "\n").count == rows(photo).split(separator: "\n").count)
    // the photo itself
    removed = try out(photo)
    try FileManager.default.removeItem(at: bin.appending(path: "A.jpg"))
    #expect(stays(removed) == "It’s no longer in the Trash.")
    #expect(names(folder).isEmpty && names(bin) == ["A.jpg.xmp"] && rows(photo).isEmpty)
  }

  @Test func nothingIsWrittenOver() throws {
    let photo = try shot("A.jpg")
    #expect(marks(4).write(image: photo))
    let removed = try out(photo), gone = files(bin)
    for name in ["A.jpg", "A.jpg.xmp"] {
      let new = makeFile(folder.appending(path: name), "another")
      #expect(stays(removed) == "Another file is in its place.")
      #expect(files(folder) == [name: Data("another".utf8)] && files(bin) == gone && rows(photo).isEmpty)
      try FileManager.default.removeItem(at: new)
    }
    // it can still come back
    #expect(stays(removed) == nil)
    #expect(names(folder) == ["A.jpg", "A.jpg.xmp"] && !rows(photo).isEmpty)
  }

  // deleted in the Finder after the photo was: undo makes it again
  @Test func aFolderThatIsGoneIsMadeAgain() throws {
    let trip = folder.appending(path: "trip/day 1")
    try FileManager.default.createDirectory(at: trip, withIntermediateDirectories: true)
    let photo = try shot("A.jpg", in: trip)
    #expect(marks(4).write(image: photo))
    let before = rows(photo), removed = try out(photo)
    try FileManager.default.removeItem(at: folder.appending(path: "trip"))
    // not for a photo that cannot come back
    let kept = bin.appending(path: "A.jpg"), aside = folder.appending(path: "aside.jpg")
    try FileManager.default.moveItem(at: kept, to: aside)
    #expect(stays(removed) == "It’s no longer in the Trash." && names(folder) == ["aside.jpg"])
    try FileManager.default.moveItem(at: aside, to: kept)
    // nor if the library cannot be written
    dte_test_fail_commits(1)
    let failed = stays(removed)
    dte_test_fail_commits(0)
    #expect(failed == "The library could not be written." && names(folder).isEmpty && names(bin) == ["A.jpg", "A.jpg.xmp"])
    #expect(stays(removed) == nil)
    #expect(names(trip) == ["A.jpg", "A.jpg.xmp"] && rows(photo) == before && names(bin).isEmpty)
  }

  @Test func oneTheUserPutBackIsTakenAsItIs() throws {
    let photo = try shot("A.jpg")
    #expect(marks(4).write(image: photo))
    let before = rows(photo), removed = try out(photo)
    try FileManager.default.moveItem(at: bin.appending(path: "A.jpg"), to: folder.appending(path: "A.jpg"))
    #expect(stays(removed) == nil)
    #expect(names(folder) == ["A.jpg", "A.jpg.xmp"] && names(bin).isEmpty && rows(photo) == before)
  }

  // MARK: the library's rows

  @Test func aGroupIsAsItWas() throws {
    let photos = try ["A.jpg", "B.jpg", "C.jpg"].map { try shot($0) }
    #expect(dte_library_exec("UPDATE main.images SET group_id = \(photos[0]) WHERE id IN (\(photos[1]), \(photos[2]))") == 0)
    let before = photos.map(rows)
    let first = try out(photos[0])
    #expect(rows(photos[2]).contains("group_id=\(photos[1])"))
    let second = try out(photos[1])
    #expect(rows(photos[2]).contains("group_id=\(photos[2])"))
    #expect(stays(second) == nil && stays(first) == nil)
    #expect(photos.map(rows) == before)
  }

  // the library drops the name with the last photo that has it
  @Test func aCamerasNameThatCameAgainMeanwhile() throws {
    let photo = try shot("A.jpg"), n = photo + 3_000_000
    let set = "UPDATE main.images SET maker_id = \(n), camera_id = \(n) WHERE id = "
    #expect(dte_library_exec("""
      INSERT INTO main.makers VALUES (\(n), 'Maker \(n)'); INSERT INTO main.cameras VALUES (\(n), 'Maker \(n)', 'One', 'One'); \(set) \(photo)
      """) == 0)
    let before = rows(photo)
    var removed = try out(photo)
    #expect(stays(removed) == nil && rows(photo) == before)
    removed = try out(photo)
    let other = try shot("B.jpg")
    #expect(dte_library_exec("""
      INSERT INTO main.makers VALUES (\(n + 1), 'Maker \(n)'); INSERT INTO main.cameras VALUES (\(n + 1), 'Maker \(n)', 'One', 'One');
      UPDATE main.images SET maker_id = \(n + 1), camera_id = \(n + 1) WHERE id = \(other)
      """) == 0)
    #expect(stays(removed) == nil)
    #expect(rows(photo).contains("maker_id=\(n + 1) ") && rows(photo).contains("camera_id=\(n + 1) "))
  }

  @Test func removedFromTheLibraryTheFilesStay() throws {
    let photo = try shot("A.jpg")
    #expect(marks(3, .none, [.red]).write(image: photo))
    let before = rows(photo), there = files(folder)
    let removed = try #require(try PhotoRemoval.takeOut(photo, to: nil))
    #expect(rows(photo).isEmpty && files(folder) == there)
    #expect(stays(removed) == nil)
    #expect(rows(photo) == before && files(folder) == there)
  }

  // MARK: at the same time

  // thumbnails, the look at a photo, marks and an import of the folder, while
  // it goes and comes back: none leaves a sidecar or a row behind
  @Test func whatGoesOnMeanwhileBringsNothingBack() async throws {
    let url = try raw("A.cr2"), photo = try add(url)
    #expect(marks(3).write(image: photo))
    let going = Mutex(true), trash = trash, engine = Fixture.engine
    try await withThrowingTaskGroup(of: Void.self) { group in
      let others: [@Sendable () -> Void] = [
        { var w: Int32 = 0, h: Int32 = 0; dte_free(dte_photo_render(Int32(photo), 256, &w, &h)) },
        { _ = engine.open(photo: photo)?.atDefaults },
        { _ = PhotoLibrary.measure(photo) },
        { _ = PhotoLibrary.path(of: photo) },
        { var m = dte_marks(stars: 3, flag: 0, labels: 0); _ = dte_image_set_marks(Int32(photo), &m) },
        { _ = PhotoLibrary.captureTime(of: url.path) },
      ]
      for work in others {
        group.addTask { await DispatchQueue.global().run { while going.withLock({ $0 }) { work() } } }
      }
      let names = { (try? FileManager.default.contentsOfDirectory(atPath: self.folder.path)) ?? [] }
      // also if it throws
      defer { going.withLock { $0 = false } }
      for _ in 0..<15 {
        let removed = try #require(await DispatchQueue.global().run { try? PhotoRemoval.takeOut(photo, to: trash) })
        #expect(rows(photo).isEmpty)
        try await Task.sleep(for: .milliseconds(20))
        #expect(names().isEmpty)
        let left = await DispatchQueue.global().run { () -> String? in
          do throws(RemovalProblem) { return try PhotoRemoval.putBack(removed)?.reason } catch { return error.reason }
        }
        #expect(left == nil)
        try await Task.sleep(for: .milliseconds(20))
        // one may be on its way to the disk just now
        #expect(names().filter { !$0.hasSuffix(".part") }.sorted() == ["A.cr2", "A.cr2.xmp"])
      }
      going.withLock { $0 = false }
      try await group.waitForAll()
    }
    #expect(PhotoMarks.read(image: photo) == marks(3))
    #expect(Fixture.engine.open(photo: photo)?.render() != nil)
  }

  // MARK: which Trash

  @Test func noTestRunGetsTheUsersTrash() throws {
    let photo = try shot("A.jpg")
    for environment in [["DARKROOM_AUTOMATION": "/tmp/s"], ["DARKROOM_BENCH": "1"]] {
      let removed = try out(photo, to: .of(environment, home: bin.path))
      #expect(removed.files[0].to.hasPrefix(bin.path + "/"))
      #expect(stays(removed) == nil)
    }
  }

  /// the one test that uses the Mac's Trash: its own file, taken out again by
  /// the path the call gave
  @Test func theMacsTrash() throws {
    let name = "darkroom-test-\(UUID().uuidString).jpg"
    let photo = try shot(name)
    let removed = try out(photo, to: .of([:], home: bin.path))
    let there = try #require(removed.files.first?.to)
    defer { if (there as NSString).lastPathComponent.contains("darkroom-test-") { try? FileManager.default.removeItem(atPath: there) } }
    #expect(there.contains("Trash") && names(folder).isEmpty && names(bin).isEmpty && FileID(there) != nil)
    #expect(stays(removed) == nil)
    #expect(names(folder) == [name] && FileID(there) == nil)
  }
}
