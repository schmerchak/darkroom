import CDTEngine
import Foundation
import Testing
@testable import DarktableKit

/// photos whose files were moved outside the app, and their way back to them
@Suite(.serialized) @MainActor
struct PhotoRelocationTests {
  let old = emptyFolder("old"), new = emptyFolder("new-place")

  init() { _ = Fixture.engine }

  private func raw(_ url: URL) throws -> URL {
    try FileManager.default.copyItem(at: Fixture.repo.appending(path: "src/tests/integration/images/mire1.cr2"), to: url)
    return url
  }
  private func add(_ url: URL) throws -> Int {
    guard case .added(let photo, _) = PhotoLibrary.add(url.path) else { throw EngineError(description: "\(url) was not added") }
    return photo
  }
  /// an edited one, with a title, stars and its sidecar
  private func edited(_ name: String, exposure: Double = 1.25) throws -> (Int, URL) {
    let url = try raw(old.appending(path: name)), photo = try add(url)
    try edit(photo, exposure)
    let session = try #require(Fixture.engine.open(photo: photo))
    #expect(session.write(.text(.title, "Dunes")))
    #expect(PhotoMarks(stars: 3, flag: .pick, labels: [.red]).write(image: photo))
    return (photo, url)
  }
  private func edit(_ photo: Int, _ exposure: Double) throws {
    let session = try #require(Fixture.engine.open(photo: photo))
    session.set(op: "exposure", field: "exposure", value: exposure)
    #expect(session.save())
  }
  private func exposure(_ photo: Int) -> Double? { Fixture.engine.open(photo: photo)?.get(op: "exposure", field: "exposure") }
  private func rows(_ photo: Int) -> String {
    let text = dte_test_rows(Int32(photo))
    defer { dte_free(text) }
    return String(cString: text!)
  }
  private func move(_ from: URL, _ to: URL, sidecar: Bool = true) throws {
    try FileManager.default.moveItem(at: from, to: to)
    if sidecar { try FileManager.default.moveItem(atPath: from.path + ".xmp", toPath: to.path + ".xmp") }
  }
  private func names(_ url: URL) -> [String] { try! FileManager.default.contentsOfDirectory(atPath: url.path).filter { $0 != ".DS_Store" }.sorted() }
  private func here() async -> [LibraryPhoto] {
    let folders = await PhotoLibrary.folders().filter { $0.path.hasSuffix("/" + new.lastPathComponent) || $0.path.hasSuffix("/" + old.lastPathComponent) }.map(\.id)
    return await PhotoLibrary.photos(in: .all).filter { folders.contains($0.folder) }
  }
  private func reason(_ work: () throws(RemovalProblem) -> Void) -> String? {
    do { try work(); return nil } catch { return error.reason }
  }

  @Test(arguments: [true, false]) func movedItKeepsAllItHas(withSidecar: Bool) throws {
    let (photo, url) = try edited("A.cr2"), to = new.appending(path: "A.cr2"), before = rows(photo)
    try move(url, to, sidecar: withSidecar)
    #expect(PhotoRelocation.isFile(to.path, of: photo))
    let done = try PhotoRelocation.locate(photo, at: to.path)
    #expect(done.now == photo && done.gone.isEmpty && PhotoLibrary.path(of: photo).map { PhotoFiles.realPath($0) } == PhotoFiles.realPath(to.path))
    #expect(exposure(photo) == 1.25 && PhotoMarks.read(image: photo)?.stars == 3)
    // its edits are beside it again
    #expect(names(new) == ["A.cr2", "A.cr2.xmp"])
    try PhotoRelocation.undo(done)
    #expect(PhotoLibrary.path(of: photo) == url.path && PhotoLibrary.state(of: photo) == .missing)
    if withSidecar { #expect(rows(photo) == before) }
    // and once more
    #expect(try PhotoRelocation.locate(photo, at: to.path).now == photo && exposure(photo) == 1.25)
  }

  // it was open a moment ago, and what was read of it is in memory
  @Test func undoneItCannotBeOpened() throws {
    let (photo, url) = try edited("A.cr2"), to = new.appending(path: "A.cr2")
    try move(url, to)
    let done = try PhotoRelocation.locate(photo, at: to.path)
    var session = Fixture.engine.open(photo: photo)
    _ = session?.render()
    #expect(session != nil)
    session = nil
    try PhotoRelocation.undo(done)
    #expect(Fixture.engine.open(photo: photo) == nil)
  }

  @Test func renamedItKeepsAllItHas() throws {
    let (photo, url) = try edited("A.cr2"), to = old.appending(path: "Dunes.cr2")
    try move(url, to)
    let done = try PhotoRelocation.locate(photo, at: to.path)
    #expect(PhotoLibrary.path(of: photo)?.hasSuffix("/Dunes.cr2") == true && exposure(photo) == 1.25)
    try PhotoRelocation.undo(done)
    #expect(PhotoLibrary.path(of: photo) == url.path)
  }

  // the folder was looked through before it was found: the file came in anew
  @Test(arguments: [true, false]) func aCopyWithNothingOfItsOwnBecomesOneWithIt(withSidecar: Bool) async throws {
    let (photo, url) = try edited("A.cr2"), to = new.appending(path: "A.cr2")
    try move(url, to, sidecar: withSidecar)
    let copy = try add(to), before = rows(copy)
    let done = try PhotoRelocation.locate(photo, at: to.path)
    #expect(done.now == photo && done.gone == [copy] && rows(copy).isEmpty)
    #expect(await here().map(\.id) == [photo] && exposure(photo) == 1.25)
    #expect(names(new) == ["A.cr2", "A.cr2.xmp"])
    try PhotoRelocation.undo(done)
    #expect(rows(copy) == before && PhotoLibrary.state(of: photo) == .missing)
  }

  @Test func bothEditedTheyAreVersions() async throws {
    let (photo, url) = try edited("A.cr2"), to = new.appending(path: "A.cr2")
    try move(url, to, sidecar: false)
    let copy = try add(to)
    try edit(copy, -0.5)
    let done = try PhotoRelocation.locate(photo, at: to.path)
    #expect(done.now == photo && done.gone.isEmpty)
    let both = await here()
    #expect(Set(both.map(\.id)) == [photo, copy] && Set(both.map(\.version)).count == 2)
    #expect(exposure(photo) == 1.25 && exposure(copy) == -0.5)
    // each has a sidecar of its own, and none was set aside
    #expect(names(new) == ["A.cr2", "A.cr2.xmp", "A_01.cr2.xmp"])
    try PhotoRelocation.undo(done)
    #expect(PhotoLibrary.state(of: photo) == .missing && exposure(copy) == -0.5 && rows(copy).contains(" version=0"))
  }

  @Test func withoutEditsTheOtherOneStays() async throws {
    let url = try raw(old.appending(path: "A.cr2")), photo = try add(url), to = new.appending(path: "A.cr2")
    try move(url, to, sidecar: false)
    let copy = try add(to)
    try edit(copy, -0.5)
    let done = try PhotoRelocation.locate(photo, at: to.path)
    #expect(done.now == copy && done.gone == [photo] && exposure(copy) == -0.5)
    #expect(await here().map(\.id) == [copy])
    try PhotoRelocation.undo(done)
    #expect(await Set(here().map(\.id)) == [photo, copy])
  }

  @Test func whatAnotherSidecarSaysIsKept() throws {
    let (photo, url) = try edited("A.cr2"), to = new.appending(path: "A.cr2")
    try move(url, to, sidecar: false)
    let theirs = "<?xml version=\"1.0\"?><x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" xmp:Rating=\"1\"/></rdf:RDF></x:xmpmeta>"
    makeFile(new.appending(path: "A.cr2.xmp"), theirs)
    try FileManager.default.setAttributes([.modificationDate: Date.now - 1000], ofItemAtPath: new.path + "/A.cr2.xmp")
    let done = try PhotoRelocation.locate(photo, at: to.path)
    #expect(names(new) == ["A.cr2", "A.cr2.other.xmp", "A.cr2.xmp"])
    #expect(PhotoMarks.read(image: photo)?.stars == 3)
    #expect(try String(contentsOf: new.appending(path: "A.cr2.other.xmp"), encoding: .utf8) == theirs)
    try PhotoRelocation.undo(done)
    #expect(try names(new) == ["A.cr2", "A.cr2.xmp"] && String(contentsOf: new.appending(path: "A.cr2.xmp"), encoding: .utf8) == theirs)
  }

  @Test func allVersionsGoAlong() async throws {
    let (photo, url) = try edited("A.cr2")
    for name in ["B.cr2.xmp", "B_01.cr2.xmp"] { try FileManager.default.copyItem(atPath: url.path + ".xmp", toPath: old.path + "/" + name) }
    let b = try raw(old.appending(path: "B.cr2"))
    let first = try add(b), two = await here().filter { $0.name == "B.cr2" }.map(\.id)
    try #require(two.count == 2 && two.contains(first) && !two.contains(photo))
    try FileManager.default.moveItem(at: b, to: new.appending(path: "B.cr2"))
    let done = try PhotoRelocation.locate(two[1], at: new.path + "/B.cr2")
    #expect(two.allSatisfy { PhotoLibrary.path(of: $0)?.hasSuffix(new.lastPathComponent + "/B.cr2") == true })
    try PhotoRelocation.undo(done)
    #expect(two.allSatisfy { PhotoLibrary.path(of: $0) == b.path } && PhotoLibrary.path(of: photo) == url.path)
  }

  @Test func anotherPictureHasItsOwnMetadata() throws {
    let (photo, url) = try edited("A.cr2"), to = new.appending(path: "Other.jpg"), before = rows(photo)
    try FileManager.default.removeItem(at: url)
    try PhotoTrashTests.picture.write(to: to)
    #expect(!PhotoRelocation.isFile(to.path, of: photo))
    let done = try PhotoRelocation.locate(photo, at: to.path, isOther: true)
    #expect(rows(photo) != before && PhotoMarks.read(image: photo)?.stars == 3)
    try PhotoRelocation.undo(done)
    func taken(_ rows: String) -> Substring? { rows.split(separator: " ").first { $0.hasPrefix("datetime_taken=") } }
    #expect(taken(rows(photo)) == taken(before) && PhotoLibrary.path(of: photo) == url.path)
  }

  @Test func whatCannotBeChangesNothing() throws {
    let (photo, url) = try edited("A.cr2"), to = new.appending(path: "A.cr2"), before = rows(photo)
    _ = try raw(to)
    #expect(reason { () throws(RemovalProblem) in _ = try PhotoRelocation.locate(photo, at: to.path) } == "Its file is where it was.")
    try FileManager.default.removeItem(at: url)
    let text = makeFile(new.appending(path: "notes.txt"), "x").path
    #expect(reason { () throws(RemovalProblem) in _ = try PhotoRelocation.locate(photo, at: text) } == "“notes.txt” isn’t a photo file.")
    dte_test_fail_commits(1)
    let failed = reason { () throws(RemovalProblem) in _ = try PhotoRelocation.locate(photo, at: to.path) }
    dte_test_fail_commits(0)
    #expect(failed == RemovalProblem.library.reason && rows(photo) == before && names(new) == ["A.cr2", "notes.txt"])
    #expect(try PhotoRelocation.locate(photo, at: to.path).now == photo)
  }
}
