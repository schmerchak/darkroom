import CDTEngine
import Foundation
import Testing
@testable import DarktableKit

@MainActor struct PhotoStepsTests {
  /// opens as the app's do: the last asked for is the one shown
  @Test func stepsTakenQuicklyOpenTheLastAlone() async {
    let queue = OpenQueue()
    var opened: [Int] = []
    for photo in 1...20 {
      queue.enqueue(after: .milliseconds(50)) { _ in opened.append(photo) }
      if photo == 10 { try? await Task.sleep(for: .milliseconds(5)) }
    }
    await queue.finished()
    #expect(opened == [20])
  }

  // the first press opens at once, and is in the engine as the others come
  @Test func oneOvertakenInTheEngineIsNotShown() async {
    let queue = OpenQueue()
    var opened: [Int] = [], shown: [Int] = []
    let (reached, reach) = AsyncStream.makeStream(of: Void.self), (gate, go) = AsyncStream.makeStream(of: Void.self)
    func open(_ photo: Int, after rest: Duration) {
      queue.enqueue(after: rest) { latest in
        opened.append(photo)
        reach.yield()
        if photo == 1 { for await _ in gate { break } }
        if latest() { shown.append(photo) }
      }
    }
    open(1, after: .zero)
    for await _ in reached { break }
    open(2, after: .zero)
    open(3, after: .milliseconds(1))
    go.yield()
    await queue.finished()
    #expect(opened == [1, 3] && shown == [3])
    // back to a file asked for by its path
    queue.enqueue(after: .milliseconds(20)) { _ in shown.append(4) }
    queue.enqueue { latest in if latest() { shown.append(5) } }
    await queue.finished()
    #expect(shown == [3, 5])
    queue.enqueue(after: .milliseconds(1)) { _ in shown.append(6) }
    queue.cancel()
    await queue.finished()
    #expect(shown == [3, 5])
  }

  @Test func onlyThePhotoItselfWaitsForItsSaving() async {
    let closing = ClosingPhotos()
    let (gate, go) = AsyncStream.makeStream(of: Void.self)
    var done: [String] = []
    closing.add(1) { for await _ in gate { break }; done.append("1") }
    closing.add(2) { done.append("2") }
    await closing.closed(2)
    await closing.closed(3)
    #expect(done == ["2"] && !closing.isEmpty)
    // left again before the first was saved: in order
    closing.add(1) { done.append("1 again") }
    go.yield()
    await closing.closed(1)
    #expect(done == ["2", "1", "1 again"])
    closing.add(4) { done.append("4") }
    await closing.closed()
    #expect(done.last == "4" && closing.isEmpty)
  }
}

/// marks given to a photo before the library was read
@MainActor struct EarlyMarksTests {
  /// a library whose reads and writes wait for `gate`
  final class Library: @unchecked Sendable {
    let gate = NSLock(), lock = NSLock()
    private var held: [Int: PhotoMarks] = [:]
    func shut() { gate.lock() }
    func open() { gate.unlock() }
    subscript(photo: Int) -> PhotoMarks {
      get { lock.withLock { held[photo] ?? PhotoMarks() } }
      set { lock.withLock { held[photo] = newValue } }
    }
  }
  let library = Library(), undo = UndoManager()
  let current: CurrentMarks

  init() {
    current = CurrentMarks(writer: LibraryWriter { [library] c in library.gate.withLock { library[c.image] = c.marks }; return true },
                           read: { [library] photo in library.gate.withLock { library[photo] } })
    undo.groupsByEvent = false
    current.undoManager = undo
  }

  func settle() async {
    for _ in 0..<5 {
      await current.flushed()
      await Task { @MainActor in }.value
      try? await Task.sleep(for: .milliseconds(2))
    }
  }

  @Test func aMarkGivenBeforeTheyAreReadKeepsTheOthers() async {
    library[1] = PhotoMarks(stars: 4, flag: .none, labels: [.red])
    library.shut()
    // the list was read before the stars were given
    current.show(1, expected: PhotoMarks(stars: 1, flag: .none, labels: []))
    #expect(current.marks.stars == 1)
    current.set(.pick)
    #expect(current.marks == PhotoMarks(stars: 1, flag: .pick, labels: []))
    library.open()
    await settle()
    let want = PhotoMarks(stars: 4, flag: .pick, labels: [.red])
    #expect(current.marks == want && library[1] == want && undo.undoActionName == "Pick")
    undo.undo()
    await settle()
    #expect(library[1] == PhotoMarks(stars: 4, flag: .none, labels: [.red]))
  }

  // a mark, the next photo, a mark, faster than the library answers
  @Test func cullingFastLosesNone() async {
    library.shut()
    for photo in 1...50 {
      current.show(photo, expected: PhotoMarks())
      current.set(photo % 2 == 0 ? .pick : .reject)
      if photo % 5 == 0 { current.rate(3) }
      // back to the last, and on again
      if photo % 7 == 0 { current.show(photo - 1, expected: PhotoMarks()); current.set(.blue) }
      if photo == 25 { library.open(); await settle(); library.shut() }
    }
    library.open()
    await settle()
    for photo in 1...50 {
      var want = PhotoMarks()
      want.set(photo % 2 == 0 ? .pick : .reject)
      if photo % 5 == 0 { want.rate(3) }
      if photo < 50, photo % 7 == 6 { want.label = .blue }
      #expect(library[photo] == want, "photo \(photo)")
    }
  }

  @Test func quittingWritesThem() {
    library[1] = PhotoMarks(stars: 2, flag: .none, labels: [])
    current.show(1, expected: PhotoMarks())
    current.set(.reject)
    current.show(2, expected: PhotoMarks())
    current.set(.pick)
    current.flush()
    #expect(library[1] == PhotoMarks(stars: 2, flag: .reject, labels: []) && library[2].flag == .pick)
  }
}

@Suite(.serialized) @MainActor struct OpenPhotoTests {
  let engine = Fixture.engine

  @Test func byIdAsTheLibraryHasIt() throws {
    let path = Fixture.raw
    var id = 0
    do {
      let s = try #require(engine.open(path: path))
      id = s.libraryID
      s.set(op: "exposure", field: "exposure", value: 1.5)
    }
    #expect(PhotoLibrary.path(of: id).map { URL(filePath: $0).lastPathComponent } == URL(filePath: path).lastPathComponent)
    // what the sidecar says is not read
    try "nonsense".write(toFile: path + ".xmp", atomically: true, encoding: .utf8)
    let s = try #require(engine.open(photo: id))
    #expect(s.libraryID == id && s.get(op: "exposure", field: "exposure") == 1.5 && s.render() != nil)
  }

  @Test func whatIsNotThereOpensNothing() throws {
    let path = Fixture.raw
    let id = try #require(engine.open(path: path)).libraryID
    engine.forget(photo: id)
    try FileManager.default.moveItem(atPath: path, toPath: path + ".away")
    #expect(engine.open(photo: id) == nil && !engine.prepare(photo: id) && engine.open(photo: 99_999_999) == nil)
    // its disk is back
    try FileManager.default.moveItem(atPath: path + ".away", toPath: path)
    #expect(engine.prepare(photo: id) && dte_image_decoded(Int32(id), 0) != 0 && engine.open(photo: id) != nil)
  }

  // opened again by whatever path, the photo in the window is known for it
  @Test func itsFileIsKnownByAnyWayThere() throws {
    let path = Fixture.raw, link = Fixture.scratch.appending(path: "link-\(UUID())").path
    let id = try #require(engine.open(path: path)).libraryID
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: URL(filePath: path).deletingLastPathComponent().path)
    for way in [path, link + "/" + URL(filePath: path).lastPathComponent] { #expect(PhotoLibrary.isFile(way, of: id)) }
    // a copy is another photo
    #expect(!PhotoLibrary.isFile(Fixture.raw, of: id) && !PhotoLibrary.isFile(path, of: 99_999_999))
    try FileManager.default.removeItem(atPath: path)
    #expect(!PhotoLibrary.isFile(path, of: id))
  }

  @Test func aDuplicateHasAnEditOfItsOwn() throws {
    let path = Fixture.raw
    let first = try #require(engine.open(path: path))
    let id = first.libraryID, start = first.get(op: "exposure", field: "exposure")
    let two = id + 2_000_000
    #expect(dte_library_exec("""
      CREATE TEMP TABLE one AS SELECT * FROM main.images WHERE id = \(id);
      UPDATE one SET id = \(two), version = 1; INSERT INTO main.images SELECT * FROM one; DROP TABLE one;
      """) == 0)
    for (photo, value) in [(id, 0.5), (two, 2.0)] {
      let s = try #require(engine.open(photo: photo))
      s.set(op: "exposure", field: "exposure", value: value)
    }
    for (photo, value) in [(id, 0.5), (two, 2.0)] {
      #expect(try #require(engine.open(photo: photo)).get(op: "exposure", field: "exposure") == value)
    }
    // the row says it was set up, and it has no history: darktable takes it
    // for an old edit, which upset the workflow of all photos opened later
    #expect(try #require(engine.open(path: Fixture.raw)).get(op: "exposure", field: "exposure") == start)
    // and an export of its own
    let out = Fixture.scratch.appending(path: "duplicate-\(UUID())")
    var settings = ExportSettings()
    settings.folder = out.path
    let result = try #require(engine.export(settings, paths: ["\(id)", "\(two)"])).run()
    #expect(result.images.map(\.source).allSatisfy { $0.hasSuffix((path as NSString).lastPathComponent) })
    let sizes = try result.files.map { try Data(contentsOf: URL(filePath: $0)) }
    #expect(sizes.count == 2 && sizes[0] != sizes[1])
    let own = (path as NSString).deletingPathExtension + "_01.cr2.xmp"
    #expect(FileManager.default.fileExists(atPath: own) && FileManager.default.fileExists(atPath: path + ".xmp"))
  }

  // left for the next photo, which opens beside its saving
  @Test func theEditOfThePhotoLeftIsSavedBesideTheNextOnesOpening() async throws {
    let ids = try (0..<3).map { _ in try #require(engine.open(path: Fixture.raw)).libraryID }
    var last: EditSession?
    for round in 1...4 {
      for id in ids {
        let left = last
        last = nil
        async let closed: Void = Task.detached { _ = left }.value
        let engine = engine
        last = await Task.detached { engine.open(photo: id) }.value
        await closed
        let s = try #require(last)
        if round > 1 { #expect(s.get(op: "exposure", field: "exposure") == Double(round - 1) / 4) }
        s.set(op: "exposure", field: "exposure", value: Double(round) / 4)
      }
    }
    last = nil
    for id in ids { #expect(try #require(engine.open(photo: id)).get(op: "exposure", field: "exposure") == 1) }
  }

  /// a photo alone in a folder, for what is done to the folder
  private func photo() throws -> String {
    let folder = Fixture.scratch.appending(path: "alone-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appending(path: "a.cr2").path
    try FileManager.default.copyItem(atPath: Fixture.raw, toPath: path)
    return path
  }

  private func edit(_ path: String, _ value: Double) throws -> Bool {
    let s = try #require(engine.open(path: path))
    s.set(op: "exposure", field: "exposure", value: value)
    return s.save()
  }

  private func exposure(_ path: String) throws -> Double? {
    try #require(engine.open(path: path)).get(op: "exposure", field: "exposure")
  }

  // the edit reached the library but not the sidecar: a full disk, or the
  // app was killed between the two
  @Test func anEditTheSidecarMissedIsKept() throws {
    let path = try photo(), files = FileManager.default
    #expect(try edit(path, 1))
    let old = try Data(contentsOf: URL(filePath: path + ".xmp"))
    // where the sidecar is written first
    let part = URL(filePath: path).deletingLastPathComponent().appending(path: ".a.cr2.xmp.part/x")
    try files.createDirectory(at: part, withIntermediateDirectories: true)
    #expect(try !edit(path, 2))
    #expect(try exposure(path) == 2)
    #expect(try exposure(path) == 2)
    // one that another application wrote since is newer than both
    try old.write(to: URL(filePath: path + ".xmp"))
    try files.setAttributes([.modificationDate: Date.now + 60], ofItemAtPath: path + ".xmp")
    #expect(try exposure(path) == 1)
    // and once it can be written they agree again
    try files.removeItem(at: part.deletingLastPathComponent())
    #expect(try edit(path, 3))
    #expect(try exposure(path) == 3)
    try old.write(to: URL(filePath: path + ".xmp"))
    #expect(try exposure(path) == 1)
  }

  // the sidecar the app wrote itself, a while after the photo was opened
  @Test func aFolderLockedAfterASaveKeepsWhatTheLibraryHolds() throws {
    let path = try photo(), folder = URL(filePath: path).deletingLastPathComponent().path
    do {
      let s = try #require(engine.open(path: path))
      #expect(dte_library_exec("UPDATE main.images SET write_timestamp = write_timestamp - 100 WHERE id = \(s.libraryID)") == 0)
      s.set(op: "exposure", field: "exposure", value: 1)
      #expect(s.save())
      try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
      s.set(op: "exposure", field: "exposure", value: 2)
    }
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
    #expect(try exposure(path) == 2)
  }

  // the sidecar there cannot be written, and is older than what the library
  // was given since
  @Test func aFolderThatCannotBeWrittenKeepsWhatTheLibraryHolds() throws {
    let folder = Fixture.scratch.appending(path: "read-only-\(UUID())"), files = FileManager.default
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appending(path: "a.cr2").path
    try files.copyItem(atPath: Fixture.raw, toPath: path)
    do {
      let s = try #require(engine.open(path: path))
      s.set(op: "exposure", field: "exposure", value: 1)
    }
    let old = try Data(contentsOf: URL(filePath: path + ".xmp"))
    var id = 0
    func reopened(_ value: Double, _ stars: Int) throws {
      let s = try #require(engine.open(path: path))
      id = s.libraryID
      #expect(s.get(op: "exposure", field: "exposure") == value && PhotoMarks.read(image: id)?.stars == stars)
    }
    try reopened(1, 0)
    try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
    do {
      let s = try #require(engine.open(path: path))
      s.set(op: "exposure", field: "exposure", value: 2)
    }
    #expect(!PhotoMarks(stars: 4, flag: .none, labels: []).write(image: id))
    try reopened(2, 4)
    // one put there since is another's
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    try old.write(to: URL(filePath: path + ".xmp"))
    try files.setAttributes([.modificationDate: Date.now + 60], ofItemAtPath: path + ".xmp")
    try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    try reopened(1, 0)
  }
}
