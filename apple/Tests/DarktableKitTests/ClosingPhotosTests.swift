import CDTEngine
import Foundation
import Testing
@testable import DarktableKit

/// a photo is left while the library cannot be written, and what comes after
@Suite(.serialized) @MainActor struct ClosingPhotosTests {
  let closing = ClosingPhotos()
  final class Told { var troubles: [Bool] = [], saved: [Int] = [] }
  let told = Told()

  init() {
    closing.onTrouble = { [told] in told.troubles.append($0) }
    closing.onSaved = { [told] in told.saved.append($0) }
  }

  /// the library takes nothing of this photo until `end`: other suites' tests
  /// write to it meanwhile
  private func refuse(_ photo: Int, _ table: String = "history", _ column: String = "imgid") {
    #expect(dte_library_exec("CREATE TEMP TRIGGER full_\(table)_\(photo) BEFORE INSERT ON main.\(table) WHEN NEW.\(column) = \(photo) BEGIN SELECT RAISE(ABORT, 'full'); END") == 0)
  }
  private func end(_ photo: Int, _ table: String = "history") { #expect(dte_library_exec("DROP TRIGGER temp.full_\(table)_\(photo)") == 0) }

  private func edited(_ exposure: Double) throws -> (photo: Int, left: LeftPhoto) {
    let s = try #require(Fixture.engine.open(path: Fixture.raw) as EditSession?)
    #expect(s.set(op: "exposure", field: "exposure", value: exposure))
    return (s.libraryID, LeftPhoto(s))
  }
  private func exposure(_ photo: Int) -> Double? { Fixture.engine.open(photo: photo)?.get(op: "exposure", field: "exposure") }

  @Test func anEditTheLibraryDoesNotTakeIsKept() async throws {
    let (photo, left) = try edited(2.5)
    var saved = false
    refuse(photo)
    closing.add(photo, left, saved: { saved = true })
    // whoever waits goes on, and hears of it
    #expect(await !closing.closed(photo))
    #expect(await !closing.closed())
    #expect(!saved && !closing.isEmpty && closing.unsaved == [photo] && told.troubles == [true])
    #expect(closing.unsaved(photo)?.session?.get(op: "exposure", field: "exposure") == 2.5)
    end(photo)
    await closing.saveAgain()
    #expect(closing.isEmpty && told.troubles == [true, false] && told.saved == [photo] && left.session == nil)
    #expect(exposure(photo) == 2.5)
  }

  @Test func openedAgainItIsAsItWasLeft() async throws {
    let (photo, left) = try edited(2.5)
    var session = try #require(left.session) as EditSession?
    #expect(session!.render() != nil)
    session!.setZoom(.region(scale: 1, x: 0.4, y: 0.4))
    let look = try #require(session!.render())
    session = nil
    refuse(photo)
    closing.add(photo, left)
    #expect(await !closing.closed(photo))
    // the caches went, and it renders the same
    let again = try #require(closing.unsaved(photo)?.session)
    #expect(again.cacheBytes.full < 1 << 20)
    let frame = try #require(again.render())
    #expect(largestDifference(frame, look) < 1e-3)
    closing.reopened(photo)
    #expect(closing.isEmpty && closing.isFailing(.edit(photo)))
    #expect(again.set(op: "exposure", field: "exposure", value: 1.75))
    // left once more, still in vain, and then not
    closing.add(photo, LeftPhoto(again))
    #expect(await !closing.closed(photo))
    #expect(told.troubles == [true])
    end(photo)
    #expect(await closing.closed(photo))
    #expect(told.troubles == [true, false])
    #expect(exposure(photo) == 1.75)
  }

  @Test func openedAgainWhileItIsTried() async throws {
    let (photo, left) = try edited(2.5)
    refuse(photo)
    closing.add(photo, left)
    await closing.closed(photo)
    let session = try #require(closing.unsaved(photo)?.session)
    async let trying: Void = closing.saveAgain()
    await Task.yield()
    closing.reopened(photo)
    await trying
    // not kept beside the window's
    #expect(closing.unsaved.isEmpty)
    end(photo)
    #expect(session.saveToLibrary())
  }

  // the photo is in the window again while a try that works is under way
  @Test func openedAgainWhileItIsSaved() async throws {
    // tries are in vain at first, and then wait for `go`
    final class Log: Sendable { let works = Flag(), began = Flag(), go = DispatchSemaphore(value: 0) }
    let log = Log()
    let (photo, edit) = try edited(2.5), session = try #require(edit.session)
    let writer = MetadataWriter { _ in
      guard log.works.value else { return .failed }
      log.began.value = true
      log.go.wait()
      return .whole
    }
    writer.set(.text(.title, "Dunes"))
    let left = LeftPhoto(session, writer: writer)
    closing.add(photo, left)
    #expect(await !closing.closed(photo))
    log.works.value = true
    async let trying: Void = closing.saveAgain()
    await until { log.began.value }
    #expect(closing.unsaved(photo)?.session === session)
    closing.reopened(photo)
    log.go.signal()
    await trying
    // the window's now: it is not told as saved, and nothing of it is kept
    #expect(told.saved.isEmpty && closing.isEmpty && left.session == nil)
    #expect(session.get(op: "exposure", field: "exposure") == 2.5)
  }

  // left in crop mode and zoomed in, it opens as any photo
  @Test func openedAgainItIsOutOfCropMode() async throws {
    let (photo, left) = try edited(1)
    var session = try #require(left.session) as EditSession?
    #expect(session!.setEnabled(op: "crop", true) && session!.set(op: "crop", field: "cw", value: 0.5))
    let look = try #require(session!.render())
    session!.setCropEditing(true)
    session!.setZoom(.region(scale: 1, x: 0.4, y: 0.4))
    #expect(session!.render() != nil)
    session = nil
    refuse(photo)
    closing.add(photo, left)
    await closing.closed(photo)
    let again = try #require(closing.unsaved(photo)?.session)
    again.startOver()
    #expect(try largestDifference(#require(again.render()), look) < 1e-3)
    end(photo)
  }

  @Test func aSaveThatWorksBringsTheRest() async throws {
    let (one, left) = try edited(2.5), (two, other) = try edited(1.5)
    refuse(one)
    closing.add(one, left)
    await closing.closed()
    end(one)
    var others = 0
    closing.saveOthers = { others += 1 }
    closing.add(two, other)
    await until { closing.isEmpty && !closing.isFailing }
    await closing.saveAgain()
    #expect(others >= 1 && told.troubles == [true, false] && told.saved == [one])
    #expect(exposure(one) == 2.5 && exposure(two) == 1.5)
  }

  @Test func textsAndTagsAreKeptToo() async throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw) as EditSession?), photo = session.libraryID
    let details = PhotoDetails(), writer = MetadataWriter(session: session)
    writer.tell { [closing] in closing.tried(.texts(photo), isInLibrary: $0) }
    _ = details.open(session.photoInfo(path: ""), writer: writer)
    refuse(photo, "meta_data", "id")
    details.type(" Dunes ", in: .title)
    #expect(await !details.finished())
    await until { closing.isFailing(.texts(photo)) }
    let left = try LeftPhoto(session, writer: #require(details.close()))
    closing.add(photo, left)
    #expect(await !closing.closed(photo))
    #expect(session.photoInfo(path: "")[.title] == "" && session.photoInfo(path: "").with(writer.unwritten)[.title] == "Dunes")
    end(photo, "meta_data")
    #expect(await closing.closed(photo))
    await until { !closing.isFailing }
    #expect(told.troubles == [true, false] && writer.unwritten.isEmpty && session.photoInfo(path: "")[.title] == "Dunes")
  }

  // what cannot ever be written is no reason to ask
  @Test func whatTheLibraryCannotHaveIsNotMissing() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw) as EditSession?)
    let writer = MetadataWriter(session: session)
    writer.set(.tag("darktable|x", attached: true))
    #expect(writer.flush())
  }

  @Test func aSidecarAloneIsNotKept() async throws {
    let folder = emptyFolder("closing-locked"), path = folder.appending(path: "a.cr2").path
    try FileManager.default.moveItem(atPath: Fixture.raw, toPath: path)
    let session = try #require(Fixture.engine.open(path: path) as EditSession?), photo = session.libraryID
    #expect(session.set(op: "exposure", field: "exposure", value: 2))
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
    closing.add(photo, LeftPhoto(session))
    #expect(await closing.closed())
    #expect(closing.isEmpty && told.troubles.isEmpty)
  }

  @Test func marksTheLibraryDidNotTakeGoOnShowing() async throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw) as EditSession?), photo = session.libraryID
    let marks = CurrentMarks(), red = PhotoMarks(stars: 0, flag: .none, labels: [.red])
    marks.tell { [closing] in closing.tried(.marks, isInLibrary: $0) }
    marks.show(PhotoMarks(), of: photo)
    refuse(photo, "color_labels")
    marks.set(.red)
    #expect(await !marks.flushed())
    #expect(await marks.unwritten(of: photo) == red)
    // another photo, and back
    marks.show(PhotoMarks(), of: nil)
    marks.show(photo, expected: PhotoMarks())
    await marks.settle()
    #expect(marks.marks == red && PhotoMarks.read(image: photo) == PhotoMarks() && told.troubles == [true])
    marks.rate(2)
    end(photo, "color_labels")
    #expect(marks.flush())
    await until { !closing.isFailing }
    #expect(PhotoMarks.read(image: photo) == PhotoMarks(stars: 2, flag: .none, labels: [.red]))
  }

  // the engine's own failure of a write, without a pause: other suites write too
  @Test func aFullDisk() throws {
    let (photo, left) = try edited(2.5)
    let session = try #require(left.session), place = session.checkpoint()
    dte_test_fail_commits(1)
    let saved = [session.saveToLibrary(), session.saveToLibrary(at: place)]
    dte_test_fail_commits(0)
    #expect(saved == [false, false] && session.saveToLibrary() && exposure(photo) == 2.5)
  }
}
