import CDTEngine
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import DarktableKit

/// an export's steps, in orders a person can bring about
@MainActor struct ExportingTests {
  /// an export that ends once it is let go, or canceled
  final class Work: ExportWork {
    let state = Mutex((ran: false, canceled: false, ends: false))
    var count: Int { 3 }
    var done: Int { state.withLock { $0.ran ? 1 : 0 } }
    var at: Int? { nil }
    func run(each: (Int, ExportResult.Image) -> Void) -> ExportResult {
      state.withLock { $0.ran = true }
      while state.withLock({ !$0.canceled && !$0.ends }) { usleep(1000) }
      return ExportResult(canceled: state.withLock { $0.canceled }, images: [])
    }
    func cancel() { state.withLock { $0.canceled = true } }
    func end() { state.withLock { $0.ends = true } }
    var ran: Bool { state.withLock { $0.ran } }
  }

  let exporting = Exporting(), work = Work()
  let gate = AsyncStream.makeStream(of: Void.self)

  // the edit is being saved, which waits for a render
  @Test func stoppedBeforeItsJobIsThereItNeverRuns() async {
    var results: [ExportResult] = []
    exporting.start {
      for await _ in gate.stream { break }
      return work
    } finished: { results.append($0) } failed: { _ in Issue.record("it failed") }
    #expect(exporting.isRunning && !exporting.isStopping)
    exporting.cancel()
    #expect(exporting.isRunning && exporting.isStopping)
    gate.continuation.yield()
    await exporting.finished()
    #expect(!work.ran && results == [ExportResult(canceled: true, images: [])] && exporting.phase == .finished(results[0]))
    // the next is not stopped
    work.end()
    exporting.start { work } finished: { results.append($0) } failed: { _ in }
    await exporting.finished()
    #expect(work.ran && results.last?.canceled == false)
  }

  @Test func stoppedAsItRunsItIsWaitedFor() async {
    exporting.start { work } finished: { _ in } failed: { _ in }
    await until { exporting.phase == .running(done: 1, count: 3) }
    // a second one is not begun
    exporting.start { Work() } finished: { _ in Issue.record("two") } failed: { _ in }
    exporting.dismiss()
    #expect(exporting.isRunning)
    exporting.cancel()
    await exporting.finished()
    #expect(exporting.phase == .finished(ExportResult(canceled: true, images: [])) && !exporting.isStopping)
    exporting.dismiss()
    #expect(exporting.phase == .idle)
  }

  @Test func whatCannotBeSavedIsNotExported() async {
    var problems: [ExportProblem] = []
    exporting.start { throw ExportProblem.notSaved } finished: { _ in Issue.record("it finished") } failed: { problems.append($0) }
    await exporting.finished()
    #expect(problems == [.notSaved] && exporting.phase == .idle)
  }

  @Test func whatItDidIsOneNote() {
    func image(_ name: String, _ status: ExportResult.Image.Status = .exported, _ error: String? = nil, changed: Bool? = nil) -> ExportResult.Image {
      .init(source: "/in/\(name).cr2", status: status, files: status == .exported ? ["/out/Web/\(name).jpg"] : [], error: error, changed: changed)
    }
    func note(_ images: [ExportResult.Image], canceled: Bool = false, toPhotos: Bool = false) -> String {
      ExportResult(canceled: canceled, images: images).summary(toPhotos: toPhotos)
    }
    let two = [image("a"), image("b")], bad = image("c", .failed, "`x' could not be written")
    #expect(note([image("a")]) == "Exported to Web." && note(two) == "Exported 2 photos to Web.")
    #expect(note([image("a")], toPhotos: true) == "Added to Photos." && note(two, toPhotos: true) == "Added 2 photos to Photos.")
    #expect(note(two + [bad]) == "Exported 2 of 3 photos to Web. “c.cr2”: “x” could not be written.")
    #expect(note(two + [bad, bad]) == "Exported 2 of 4 photos to Web. There were problems with 2 photos.")
    #expect(note([bad, bad]) == "There were problems with 2 photos.")
    #expect(note([image("a"), image("b", .skipped)]) == "Exported 1 of 2 photos to Web. 1 was skipped: its file exists.")
    #expect(note([image("b", .skipped)]) == "Skipped: the file exists.")
    #expect(note([image("a"), image("b", .canceled)], canceled: true) == "Export stopped. Exported 1 of 2 photos to Web.")
    #expect(note([image("b", .canceled)], canceled: true) == "Export stopped.")
    #expect(note([image("a"), image("b", changed: true)]).hasSuffix("Web. 1 was edited during the export, and has the changes made by its turn."))
  }

  @Test func aSizeCountsAsItIsTyped() {
    func typed(_ text: String, _ range: ClosedRange<Int>) -> [String] {
      ExportSettings.typed(text, in: range).map { ["\($0.value)", $0.text] } ?? []
    }
    #expect(typed("1200", ExportSettings.longEdges) == ["1200", "1200"] && typed(" 80 ", ExportSettings.percents) == ["80", " 80 "])
    // what the export would not use does not stay in the field
    #expect(typed("200", ExportSettings.percents) == ["100", "100"] && typed("0", ExportSettings.longEdges) == ["1", "1"])
    #expect(typed("12.6", ExportSettings.percents) == ["13", "13"] && typed("1e99", ExportSettings.longEdges) == ["65535", "65535"])
    for text in ["", "-", "wide", "nan"] { #expect(typed(text, ExportSettings.percents) == []) }
  }

  @Test func sizesSavedEarlierAreHeldToo() throws {
    let s = try JSONDecoder().decode(ExportSettings.self, from: Data(#"{"percent":200,"longEdge":0}"#.utf8))
    #expect(s.percent == 100 && s.longEdge == 1)
  }
}

/// what an export reads is in the library first
@Suite(.serialized) @MainActor struct BeforeAnExportTests {
  func failing(_ table: String, _ photo: String, _ body: () async throws -> Void) async throws {
    #expect(dte_library_exec("CREATE TEMP TRIGGER full BEFORE INSERT ON main.\(table) WHEN NEW.\(photo) BEGIN SELECT RAISE(ABORT, 'full'); END") == 0)
    defer { #expect(dte_library_exec("DROP TRIGGER temp.full") == 0) }
    try await body()
  }

  @Test func anEditTheLibraryDidNotTakeIsKnown() async throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    #expect(s.set(op: "exposure", field: "exposure", value: 2))
    try await failing("history", "imgid = \(s.libraryID)") { #expect(!s.saveToLibrary() && !s.save()) }
    #expect(s.saveToLibrary() && s.save())
  }

  @Test func aSidecarThatCannotBeWrittenDoesNotStopIt() async throws {
    let folder = Fixture.scratch.appending(path: "locked-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appending(path: "a.cr2").path
    try FileManager.default.moveItem(atPath: Fixture.raw, toPath: path)
    let s = try #require(Fixture.engine.open(path: path)), details = PhotoDetails()
    _ = details.open(s.photoInfo(path: path), writer: MetadataWriter(session: s))
    let marks = CurrentMarks()
    marks.show(PhotoMarks(), of: s.libraryID)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
    #expect(s.set(op: "exposure", field: "exposure", value: 2))
    #expect(!s.save() && s.saveToLibrary())
    details.type("  A title ", in: .title)
    #expect(await details.finished())
    marks.rate(3)
    #expect(await marks.flushed())
    #expect(s.photoInfo(path: path)[.title] == "A title" && PhotoMarks.read(image: s.libraryID)?.stars == 3)
  }

  @Test func aTitleTheLibraryDidNotTakeIsKnown() async throws {
    let path = Fixture.raw
    let s = try #require(Fixture.engine.open(path: path)), details = PhotoDetails()
    _ = details.open(s.photoInfo(path: path), writer: MetadataWriter(session: s))
    details.type("A title", in: .title)
    try await failing("meta_data", "id = \(s.libraryID)") { #expect(await !details.finished()) }
    #expect(await details.finished() && s.photoInfo(path: path)[.title] == "A title")
  }

  // stepped to, and exported before its session is there
  @Test func aPhotoThatIsNotOpenIsExportedWithItsEdit() throws {
    let path = Fixture.raw, out = Fixture.scratch.appending(path: "unopened-\(UUID())")
    var id = 0
    do {
      let s = try #require(Fixture.engine.open(path: path))
      id = s.libraryID
      s.set(op: "crop", field: "cw", value: 0.5)
    }
    var settings = ExportSettings()
    settings.folder = out.path
    settings.sizeMode = .longEdge
    settings.longEdge = 300
    #expect(Fixture.engine.exportNames(settings, paths: [String(id)])?.first?.count == 1)
    let file = try #require(Fixture.engine.export(settings, paths: [String(id)])?.run().files.first)
    let image = try #require(CGImageSourceCreateWithURL(URL(filePath: file) as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
    // half of 3:2
    #expect(image.height == 300 && abs(image.width - 225) < 5)
  }
}
