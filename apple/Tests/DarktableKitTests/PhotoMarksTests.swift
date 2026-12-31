import AppKit
import CDTEngine
import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import DarktableKit

struct PhotoMarksTests {
  func marks(_ stars: Int = 0, _ flag: PhotoFlag = .none, _ labels: Set<ColorLabel> = []) -> PhotoMarks {
    PhotoMarks(stars: stars, flag: flag, labels: labels)
  }

  // Differentiate Without Color
  @Test func aLabelsLetterTellsItFromTheOthers() {
    let symbols = ColorLabel.allCases.map { $0.symbol(isLettered: true) }
    #expect(Set(symbols).count == symbols.count)
    #expect(symbols.allSatisfy { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil })
    #expect(ColorLabel.allCases.allSatisfy { $0.symbol(isLettered: false) == "circle.fill" })
  }

  @Test func aRejectKeepsTheStarsAndStarsClearIt() {
    var m = marks(3)
    m.set(.reject)
    #expect(m == marks(3, .reject))
    m.rate(2)
    #expect(m == marks(2))
    m.set(.reject)
    m.rate(0)
    #expect(m == marks())
  }

  @Test func aPickAndARejectExcludeEachOther() {
    var m = marks(4, .pick)
    m.set(.reject)
    #expect(m.flag == .reject)
    m.set(.pick)
    #expect(m == marks(4, .pick))
    m.rate(1)
    #expect(m == marks(1, .pick))
    m.set(.none)
    #expect(m == marks(1))
  }

  @Test func aClickOnTheLastStarTakesThemAway() {
    var m = marks(3)
    m.click(star: 2)
    #expect(m.stars == 2)
    m.click(star: 2)
    #expect(m.stars == 0)
    // a rejected photo's stars are given again
    m = marks(3, .reject)
    m.click(star: 3)
    #expect(m == marks(3))
  }

  @Test func oneLabelTakesThePlaceOfSeveral() {
    var m = marks(0, .none, [.blue, .yellow])
    #expect(m.label == .yellow)
    m.label = .purple
    #expect(m.labels == [.purple])
    m.label = nil
    #expect(m == marks())
  }

  @Test func keysAreTheirOwn() {
    let keys = [PhotoFlag.none, .pick, .reject].map(\.key) + InspectorMode.allCases.map(\.key) + ["f", "j"]
    #expect(Set(keys).count == keys.count)
  }
}

/// what the window shows and writes
@MainActor struct CurrentMarksTests {
  final class Written: @unchecked Sendable { var changes: [MarksChange] = [] }
  let written = Written()
  let writer: LibraryWriter<MarksChange>
  let current: CurrentMarks
  let undo = UndoManager()

  init() {
    writer = LibraryWriter { [written] in written.changes.append($0); return .whole }
    current = CurrentMarks(writer: writer)
    undo.groupsByEvent = false
    current.undoManager = undo
    current.show(PhotoMarks(), of: 7)
  }

  var changes: [PhotoMarks] { writer.flush(); return written.changes.map(\.marks) }

  @Test func aClickOnAFlagThePhotoHasTakesItOff() {
    let c = CurrentMarks(writer: LibraryWriter { _ in .whole })
    c.show(PhotoMarks(stars: 2, flag: .none, labels: []), of: 1)
    c.set(c.clicked(.pick))
    #expect(c.marks.flag == .pick)
    c.set(c.clicked(.reject))
    #expect(c.marks.flag == .reject)
    c.set(c.clicked(.reject))
    #expect(c.marks == PhotoMarks(stars: 2, flag: .none, labels: []))
  }

  @Test func eachChangeIsWrittenAndAStepOfUndo() {
    current.rate(3)
    current.set(.reject)
    current.rate(2)
    #expect(undo.undoActionName == "Rating")
    undo.undo()
    #expect(current.marks == PhotoMarks(stars: 3, flag: .reject, labels: []) && undo.undoActionName == "Reject")
    undo.undo()
    undo.undo()
    #expect(current.marks == PhotoMarks() && !undo.canUndo)
    undo.redo()
    #expect(current.marks.stars == 3 && undo.redoActionName == "Reject")
    #expect(changes.count == 7 && changes.last?.stars == 3 && written.changes.allSatisfy { $0.image == 7 })
  }

  @Test func undoBringsBackSeveralLabels() {
    let both = PhotoMarks(stars: 0, flag: .none, labels: [.red, .blue])
    current.show(both, of: 7)
    current.set(.green)
    undo.undo()
    #expect(current.marks == both)
  }

  @Test func whatItHasAlreadyIsNoStep() {
    current.set(.pick)
    current.set(.pick)
    current.rate(0)
    undo.undo()
    #expect(!undo.canUndo && changes.count == 2)
  }

  // each keeps what the change was not about, and gets its own back
  @Test func severalAreOneStep() {
    let had: [Int: PhotoMarks] = [8: PhotoMarks(stars: 5, flag: .reject, labels: [.red]), 9: PhotoMarks(stars: 2, flag: .none, labels: [])]
    var listed = had, asked: [[Int]] = []
    current.listed = { listed[$0] }
    current.onChange = { listed.merge($0) { $1 } }
    current.goToAll = { asked.append($0) }
    current.others = [7, 8, 9]
    current.rate(2)
    writer.flush()
    #expect(current.marks.stars == 2 && listed[8] == PhotoMarks(stars: 2, flag: .none, labels: [.red]))
    #expect(written.changes.map(\.image) == [7, 8])
    undo.undo()
    #expect(!undo.canUndo && undo.canRedo && current.marks == PhotoMarks() && listed[8] == had[8] && listed[9] == had[9])
    #expect(asked == [[7, 8]])
    undo.redo()
    #expect(current.marks.stars == 2 && listed[8]?.stars == 2)
    // another photo is in the window by then: they are changed all the same
    current.show(PhotoMarks(), of: 3)
    undo.undo()
    writer.flush()
    #expect(listed[8] == had[8] && listed[7] == PhotoMarks() && current.image == 3 && current.marks == PhotoMarks())
    #expect(written.changes.last { $0.image == 8 }?.marks == had[8])
    // selected alone, it is gone back to as one
    current.show(PhotoMarks(), of: 7)
    current.others = [7]
    current.rate(1)
    current.show(PhotoMarks(), of: nil)
    var gone: Int?
    current.goTo = { gone = $0 }
    undo.undo()
    #expect(gone == 7)
    current.show(PhotoMarks(), of: 3)
    undo.removeAllActions()
    // what they all have already is no step
    current.others = [8]
    current.set(.reject)
    #expect(undo.canUndo)
    undo.undo()
    #expect(listed[8] == had[8] && !undo.canUndo)
  }

  // the step says how many had something else, on the way back and forth
  @Test func aStepOfSeveralNamesThem() {
    var listed = [8: PhotoMarks(stars: 3, flag: .none, labels: []), 9: PhotoMarks(stars: 2, flag: .none, labels: [])]
    current.listed = { listed[$0] }
    current.onChange = { listed.merge($0) { $1 } }
    current.others = [7, 8, 9]
    current.set(.reject)
    #expect(undo.undoActionName == "Reject (3 Photos)")
    undo.undo()
    #expect(undo.redoActionName == "Reject (3 Photos)")
    current.rate(3)
    #expect(undo.undoActionName == "Rating (2 Photos)")
    current.others = [7, 8]
    current.set(.green)
    current.others = []
    current.rate(1)
    #expect(undo.undoActionName == "Rating")
    undo.undo()
    #expect(undo.undoActionName == "Color Label (2 Photos)" && listed[8]?.label == .green)
  }

  // the last ones first, each to what it had, wherever the window is by then
  @Test func stepsOfSeveralAndOfOneGoBackInTurn() {
    let had = [7: PhotoMarks(), 8: PhotoMarks(stars: 5, flag: .reject, labels: []), 9: PhotoMarks(stars: 1, flag: .pick, labels: [.blue])]
    var listed = had
    current.listed = { listed[$0] }
    current.onChange = { listed.merge($0) { $1 } }
    current.goToAll = { [current] photos in if !photos.contains(current.image ?? 0) { current.show(listed[photos[0]] ?? PhotoMarks(), of: photos[0]) } }
    current.goTo = { [current] in current.show(listed[$0] ?? PhotoMarks(), of: $0) }
    current.others = [7, 8, 9]
    current.set(.pick)
    current.show(listed[9]!, of: 9)
    current.rate(4)
    current.show(PhotoMarks(), of: 3)
    undo.undo()
    #expect(current.image == 9 && listed[9]?.stars == 1)
    undo.undo()
    #expect(listed == had && !undo.canUndo)
    undo.redo()
    undo.redo()
    #expect(listed[8]?.flag == .pick && listed[7]?.flag == .pick && listed[9] == PhotoMarks(stars: 4, flag: .pick, labels: [.blue]))
  }

  @Test func overThePhotoAloneItSaysHowMany() {
    current.others = [7, 8, 9]
    #expect(current.badge == nil)
    current.tellsChanges = true
    current.tellSelected()
    #expect(current.badge?.content == nil && current.badge?.photos == 3)
    current.set(.pick)
    #expect(current.badge?.content == .flag(.pick) && current.badge?.photos == 3)
    current.others = [7]
    current.set(.reject)
    #expect(current.badge?.photos == 1)
  }

  /// what a disk makes of the writes, by photo
  final class Disk: Sendable {
    let result = Mutex<@Sendable (Int) -> LibraryWrite>({ _ in .whole }), tried = Mutex<[Int]>([])
    func write(_ change: MarksChange) -> LibraryWrite {
      tried.withLock { $0.append(change.image) }
      return result.withLock { $0 }(change.image)
    }
    func answer(_ result: @escaping @Sendable (Int) -> LibraryWrite) { self.result.withLock { $0 = result } }
    /// since it was asked last
    func triedNow() -> [Int] { tried.withLock { let all = $0; $0 = []; return all } }
  }
  func set(_ photos: Range<Int>, _ writer: LibraryWriter<MarksChange>) {
    for photo in photos { writer.set(MarksChange(image: photo, marks: PhotoMarks())) }
  }

  // not all of those before again with every one
  @Test(arguments: [LibraryWrite.failed, .notInSidecar]) func manyThatCannotBeWritten(_ result: LibraryWrite) async {
    let disk = Disk(), writer = LibraryWriter<MarksChange>(pauses: [], disk.write)
    disk.answer { _ in result }
    set(0..<500, writer)
    #expect(await writer.tried() == (result != .failed) && !writer.isWriting)
    #expect(disk.triedNow().count == 500)
    set(500..<501, writer)
    #expect(await writer.tried() == (result != .failed))
    #expect(disk.triedNow() == [500])
    // none was forgotten
    #expect(writer.flush() == (result != .failed) && writer.unwritten.count == (result == .failed ? 501 : 0))
    #expect(disk.triedNow() == Array(0...500))
    disk.answer { _ in .whole }
    #expect(writer.flush() && disk.triedNow().count == 501)
    #expect(writer.flush() && disk.triedNow().isEmpty)
  }

  @Test func whatCannotBeWrittenIsTriedAgainAfterAPauseAndNotForever() async throws {
    let disk = Disk(), writer = LibraryWriter<MarksChange>(pauses: [.milliseconds(20), .milliseconds(20)], disk.write)
    disk.answer { _ in .failed }
    set(0..<2, writer)
    try await Task.sleep(for: .milliseconds(300))
    #expect(disk.triedNow().sorted() == [0, 0, 0, 1, 1, 1] && writer.unwritten.count == 2)
    // the last pause is long enough
    disk.answer { _ in disk.tried.withLock { $0.count } < 3 ? .failed : .whole }
    set(2..<3, writer)
    let start = ContinuousClock.now
    while !writer.unwritten.isEmpty, .now - start < .seconds(5) { try await Task.sleep(for: .milliseconds(5)) }
    #expect(writer.unwritten.isEmpty)
  }

  @Test func theLibraryTakesOneSoTheRestIsTried() async {
    let disk = Disk(), writer = LibraryWriter<MarksChange>(pauses: [], disk.write)
    var told: [Bool] = []
    writer.tell { told.append($0) }
    disk.answer { _ in .failed }
    set(0..<3, writer)
    #expect(await !writer.tried())
    _ = disk.triedNow()
    // its sidecar is on a disk that is still locked
    disk.answer { $0 == 9 ? .notInSidecar : .whole }
    set(9..<10, writer)
    #expect(await writer.tried() && disk.triedNow() == [9, 0, 1, 2])
    await Task.detached { DispatchQueue.main.sync {} }.value
    #expect(told == [false, false, false, true])
  }

  // photos of two disks: a locked one costs no more than one try
  @Test func sidecarsFollowOnceTheirDiskCanBeWritten() async {
    let disk = Disk(), writer = LibraryWriter<MarksChange>(pauses: [], disk.write)
    disk.answer { $0 < 100 ? .notInSidecar : .whole }
    set(0..<100, writer)
    _ = await writer.tried()
    _ = disk.triedNow()
    set(100..<101, writer)
    #expect(await writer.tried() && disk.triedNow() == [100, 0])
    disk.answer { _ in .whole }
    set(101..<102, writer)
    #expect(await writer.tried() && disk.triedNow() == [101] + Array(0..<100))
  }

  // the list is read again after each mark: that is no reason to try the others
  @Test func askingWhetherMarksAreInTriesNothing() async {
    let disk = Disk(), marks = CurrentMarks(writer: LibraryWriter(pauses: [], disk.write), read: { _ in PhotoMarks() })
    disk.answer { _ in .failed }
    marks.show(1, expected: PhotoMarks())
    marks.rate(3)
    #expect(await !marks.tried() && disk.triedNow() == [1])
    #expect(await !marks.tried() && disk.triedNow().isEmpty)
    disk.answer { _ in .whole }
    #expect(await marks.flushed())
    #expect(await marks.tried())
    // given while the photo's marks are read
    disk.answer { _ in .failed }
    marks.show(2, expected: PhotoMarks())
    marks.rate(3)
    #expect(await !marks.flushed())
  }

  @Test func withoutAPhotoNothingHappens() {
    current.set(.pick)
    current.show(PhotoMarks(), of: nil)
    current.set(.pick)
    #expect(current.marks == PhotoMarks() && changes.count == 1)
  }

  @Test func theBadgeTellsWhatTheBarCannot() {
    current.set(.pick)
    #expect(current.badge == nil)
    current.tellsChanges = true
    current.set(.pick)
    let first = current.badge
    #expect(first?.content == .flag(.pick))
    current.rate(4)
    // the first one's time is up
    if let first { current.dismiss(first) }
    #expect(current.badge?.content == .stars(4))
    undo.undo()
    #expect(current.badge?.content == .stars(0))
    if let badge = current.badge { current.dismiss(badge) }
    #expect(current.badge == nil)
  }
}

/// in the library and the sidecar. opening by path reads the sidecar over
/// the library, so what comes back has been through both
@Suite(.serialized) @MainActor
struct MarksInLibraryTests {
  func open(_ path: String) throws -> EditSession { try #require(Fixture.engine.open(path: path)) }
  func marks(_ path: String) throws -> PhotoMarks { try #require(PhotoMarks.read(image: try open(path).libraryID)) }
  func xmp(_ path: String) throws -> String { try String(contentsOfFile: path + ".xmp", encoding: .utf8) }
  func write(_ path: String, _ marks: PhotoMarks) throws -> Bool { marks.write(image: try open(path).libraryID) }

  func sidecar(_ attributes: String, _ body: String = "") -> String {
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
    <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/"
     xmlns:lr="http://ns.adobe.com/lightroom/1.0/" xmlns:other="http://example.com/other/" other:note="kept"
     \(attributes)>\(body)</rdf:Description></rdf:RDF></x:xmpmeta>
    """
  }

  /// a copy of a sidecar's photo under another name: the library knows
  /// nothing of it
  func toANewLibrary(_ path: String) throws -> String {
    let new = Fixture.raw
    try FileManager.default.copyItem(atPath: path + ".xmp", toPath: new + ".xmp")
    return new
  }

  @Test func aNewPhotoHasNone() throws {
    let path = Fixture.raw
    #expect(try marks(path) == PhotoMarks())
    #expect(!FileManager.default.fileExists(atPath: path + ".xmp"))
    #expect(PhotoMarks.read(image: 0) == nil && !PhotoMarks().write(image: 1 << 30))
  }

  nonisolated static let every = [
    PhotoMarks(stars: 5, flag: .none, labels: []), PhotoMarks(stars: 0, flag: .pick, labels: [.purple]),
    PhotoMarks(stars: 2, flag: .pick, labels: [.red, .green]), PhotoMarks(stars: 0, flag: .reject, labels: [.blue]),
  ]

  @Test(arguments: every) func theyComeBackFromTheSidecar(m: PhotoMarks) throws {
    let path = Fixture.raw
    let before = SHA256.hash(data: try Data(contentsOf: URL(filePath: path)))
    #expect(try write(path, m))
    #expect(try marks(path) == m)
    #expect(try marks(try toANewLibrary(path)) == m)
    #expect(try write(path, PhotoMarks()))
    #expect(try marks(path) == PhotoMarks())
    #expect(try marks(try toANewLibrary(path)) == PhotoMarks())
    #expect(SHA256.hash(data: try Data(contentsOf: URL(filePath: path))) == before)
  }

  // the sidecar has one value for both
  @Test func theLibraryKeepsARejectedPhotosStars() throws {
    let path = Fixture.raw
    #expect(try write(path, PhotoMarks(stars: 4, flag: .reject, labels: [])))
    #expect(try marks(path) == PhotoMarks(stars: 4, flag: .reject, labels: []))
    #expect(try marks(try toANewLibrary(path)) == PhotoMarks(stars: 0, flag: .reject, labels: []))
  }

  // as darktable can leave it: rejected, with the pick's tag still on
  @Test func pickedAndRejectedIsRejected() throws {
    let path = Fixture.raw
    try sidecar(#"xmp:Rating="-1""#, """
      <lr:hierarchicalSubject><rdf:Bag><rdf:li>darktable|picked</rdf:li></rdf:Bag></lr:hierarchicalSubject>
      """).write(toFile: path + ".xmp", atomically: true, encoding: .utf8)
    #expect(try marks(path).flag == .reject)
    #expect(try write(path, PhotoMarks()))
    #expect(try marks(path) == PhotoMarks())
  }

  @Test func infoDoesNotShowThePick() throws {
    let path = Fixture.raw
    #expect(try write(path, PhotoMarks(stars: 0, flag: .pick, labels: [])))
    let s = try open(path)
    #expect(s.write(.tag("dog", attached: true)))
    let i = s.photoInfo(path: path)
    #expect(i.tags == ["dog"] && !i.more().contains { $0.value.contains("picked") })
    #expect(!EditSession.libraryTags().contains { $0.contains("picked") })
    #expect(try marks(path).flag == .pick)
  }

  // a pick that came with a sidecar is darktable's own tag at once, which an
  // export leaves out
  @Test func anExportDoesNotTellThePick() throws {
    let path = Fixture.withSidecar(sidecar(#"xmp:Rating="3""#, """
      <lr:hierarchicalSubject><rdf:Bag><rdf:li>darktable|picked</rdf:li><rdf:li>exported dog</rdf:li></rdf:Bag></lr:hierarchicalSubject>
      """))
    #expect(try marks(path) == PhotoMarks(stars: 3, flag: .pick, labels: []))
    var s = ExportSettings()
    s.folder = Fixture.scratch.path
    s.sizeMode = .longEdge
    s.longEdge = 100
    let file = try #require(Fixture.engine.export(s, paths: [path])?.run().files.first)
    let data = try Data(contentsOf: URL(filePath: file))
    #expect(data.range(of: Data("exported dog".utf8)) != nil && data.range(of: Data("picked".utf8)) == nil)
  }

  // another application's sidecar, without a rating: the import setting is
  // used for it again at each opening
  @Test func aPhotoInTheLibraryKeepsItsStars() throws {
    let path = Fixture.raw
    #expect(try write(path, PhotoMarks(stars: 1, flag: .none, labels: [])))
    try sidecar("").write(toFile: path + ".xmp", atomically: true, encoding: .utf8)
    #expect(try marks(path).stars == 1)
    #expect(try marks(try toANewLibrary(Fixture.withSidecar(sidecar("")))) == PhotoMarks())
  }

  @Test func whatTheSidecarHeldStays() throws {
    let path = Fixture.withSidecar(sidecar(#"xmp:Rating="4" xmp:Label="Yellow""#, """
      <dc:title><rdf:Alt><rdf:li xml:lang="x-default">a title with xmp:Label="Red"</rdf:li></rdf:Alt></dc:title>
      <lr:hierarchicalSubject><rdf:Bag><rdf:li>animals|dog</rdf:li></rdf:Bag></lr:hierarchicalSubject>
      """))
    let s = try open(path)
    var m = try #require(PhotoMarks.read(image: s.libraryID))
    #expect(m == PhotoMarks(stars: 4, flag: .none, labels: [.yellow]))
    m.set(.pick)
    #expect(m.write(image: s.libraryID))
    #expect(s.set(op: "exposure", field: "exposure", value: 1.5) && s.save())
    let again = try open(path), i = again.photoInfo(path: path)
    #expect(i[.title] == #"a title with xmp:Label="Red""# && i.tags == ["animals|dog"])
    #expect(again.get(op: "exposure", field: "exposure") == 1.5)
    #expect(PhotoMarks.read(image: again.libraryID) == m)
    let text = try xmp(path)
    #expect(text.contains(#"other:note="kept""#) && text.contains(#"xmp:Label="Yellow""#))
  }

  // darktable reads another application's label before its own
  @Test func aLabelChangedHereHoldsOverTheSidecars() throws {
    for (label, to, left) in [("Red", Set([ColorLabel.green]), "Green"), ("Winner", [.blue], "Blue"),
                              ("Red", [], nil), ("Red", [.blue, .red], nil)] as [(String, Set<ColorLabel>, String?)] {
      let path = Fixture.withSidecar(sidecar("xmp:Label=\"\(label)\""))
      #expect(try write(path, PhotoMarks(stars: 0, flag: .none, labels: to)))
      #expect(try marks(path).labels == to, "\(label)")
      let text = try xmp(path)
      #expect(left.map { text.contains("xmp:Label=\"\($0)\"") } ?? !text.contains("xmp:Label"))
    }
    // one that is no color stays until a color is given
    let path = Fixture.withSidecar(sidecar(#"xmp:Label="Winner""#))
    #expect(try write(path, PhotoMarks(stars: 2, flag: .none, labels: [])))
    #expect(try xmp(path).contains(#"xmp:Label="Winner""#))
  }

  // written while an edit saves: neither loses the other
  @Test func nothingIsLostBesideAnAutosave() async throws {
    let path = Fixture.raw
    let s = try open(path)
    let image = s.libraryID
    for i in 1...20 {
      let ev = Double(i) / 10
      let m = PhotoMarks(stars: i % 6, flag: i % 2 == 0 ? .pick : .reject, labels: [.yellow])
      #expect(s.set(op: "exposure", field: "exposure", value: ev))
      async let saved = Task.detached { s.save() }.value
      async let marked = Task.detached { m.write(image: image) }.value
      let both = await (saved, marked)
      #expect(both.0 && both.1 && PhotoMarks.read(image: image) == m)
    }
    let again = try open(path)
    #expect(again.get(op: "exposure", field: "exposure") == 2)
    #expect(PhotoMarks.read(image: image) == PhotoMarks(stars: 2, flag: .pick, labels: [.yellow]))
  }

  // Reset All Settings is for the edit
  @Test func aResetLeavesThem() throws {
    let path = Fixture.raw
    let m = PhotoMarks(stars: 3, flag: .pick, labels: [.red])
    let s = try open(path)
    #expect(m.write(image: s.libraryID) && s.set(op: "exposure", field: "exposure", value: 1) && s.save())
    #expect(s.discardHistory())
    s.sync()
    #expect(s.save())
    #expect(try marks(path) == m)
  }

  // the library has it; the sidecar is tried again
  @Test func aSidecarThatCannotBeWritten() throws {
    let folder = Fixture.scratch.appending(path: "locked-marks-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appending(path: "a.cr2").path
    try FileManager.default.copyItem(atPath: Fixture.raw, toPath: path)
    let image = try open(path).libraryID
    let current = CurrentMarks()
    current.show(PhotoMarks(), of: image)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    current.set(.pick)
    current.flush()
    #expect(!FileManager.default.fileExists(atPath: path + ".xmp"))
    #expect(PhotoMarks.read(image: image)?.flag == .pick)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    current.flush()
    #expect(try xmp(path).contains("darktable|picked"))
  }

  // the same photo opened again while its first sidecar is being written:
  // the import takes away the ones darktable writes by itself, not this one
  @Test func aSidecarWrittenDuringAnOpenStays() async throws {
    for _ in 0..<5 {
      let path = Fixture.raw
      let first = try open(path)
      let engine = Fixture.engine, image = first.libraryID
      async let again = Task.detached { engine.open(path: path) != nil }.value
      async let marked = Task.detached { PhotoMarks(stars: 3, flag: .none, labels: []).write(image: image) }.value
      let both = await (again, marked)
      #expect(both.0 && both.1 && FileManager.default.fileExists(atPath: path + ".xmp"))
      #expect(PhotoMarks.read(image: image)?.stars == 3)
    }
  }
}

extension Fixture {
  static func withSidecar(_ text: String) -> String {
    let path = raw
    try! text.write(toFile: path + ".xmp", atomically: true, encoding: .utf8)
    return path
  }
}
