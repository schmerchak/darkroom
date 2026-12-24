import CDTEngine
import Foundation
import Testing
@testable import DarktableKit

/// moments two threads of the engine meet in, held still (dte_testing.c)
@Suite(.serialized) @MainActor struct EngineLockTests {
  let engine = Fixture.engine

  /// a thread of its own: one that would wait forever holds up no other test
  final class Work: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    let body: @Sendable () -> Void
    init(_ body: @escaping @Sendable () -> Void) { self.body = body }
    func start() { Thread.detachNewThread { [self] in body(); done.signal() } }
    /// false if it takes longer than a minute
    func ended() -> Bool { done.wait(timeout: .now() + 60) == .success }
    /// for C
    static let starting: @convention(c) (UnsafeMutableRawPointer?) -> Void = {
      Unmanaged<Work>.fromOpaque($0!).takeUnretainedValue().start()
    }
    var pointer: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
  }

  // an export and a thumbnail of one photo: each held the lock that the other
  // waited for
  @Test func aPhotosEditIsReadBesideDarktablesOwnReading() throws {
    // without a history yet: one is copied first, under the same lock
    guard case .added(let photo, _) = PhotoLibrary.add(Fixture.raw) else { Issue.record("not added"); return }
    let work = Work { _ = PhotoLibrary.measure(photo) }
    #expect(dte_test_loading_goes_on(Int32(photo), Work.starting, work.pointer) != 0)
    #expect(work.ended())
  }

  // the photo's file goes away while it is open, as when its disk is ejected
  @Test func aPhotoThatIsGoneGivesNoPictureAndHangsNothing() throws {
    let path = Fixture.raw
    let s = try #require(engine.open(path: path)), photo = s.libraryID
    s.setViewport(width: 300, height: 200)
    let first = try #require(s.render())
    engine.forget(photo: photo)
    try FileManager.default.moveItem(atPath: path, toPath: path + ".away")
    s.set(op: "exposure", field: "exposure", value: 2)
    // not the one before, said to be of this edit
    #expect(s.render() == nil)
    #expect(s.rawClipping() == nil)
    // the first finds that out, the second is told so
    #expect(s.rawClipping() == nil)
    let work = Work { _ = dte_image_decoded(Int32(photo), 1) }
    work.start()
    #expect(work.ended())
    // and it goes on once it is back
    try FileManager.default.moveItem(atPath: path + ".away", toPath: path)
    s.set(op: "exposure", field: "exposure", value: 1)
    let again = try #require(s.render())
    #expect(again.generation == s.generation && again.generation != first.generation)
  }

  @Test func forgettingAPhotoInUseWaitsForNothing() throws {
    let photo = try #require(engine.open(path: Fixture.raw)).libraryID
    dte_test_hold_decoded(Int32(photo), 1)
    let work = Work { _ = dte_image_decoded(Int32(photo), 1) }
    work.start()
    let ended = work.ended()
    #expect(ended)
    #expect(dte_image_decoded(Int32(photo), 0) == 1)
    dte_test_hold_decoded(Int32(photo), 0)
    if !ended { _ = work.ended() }
    engine.forget(photo: photo)
    #expect(dte_image_decoded(Int32(photo), 0) == 0)
  }

  // a new instance waits for the histograms: the value set along with it is
  // taken from the queue by then, and not yet in the edit
  @Test func aValueIsSeenWhileItWaitsToBeApplied() throws {
    let s = try #require(engine.open(path: Fixture.raw))
    s.sync()
    dte_test_hold_preview(s.handle, 1)
    s.set(op: "exposure", field: "exposure", value: 2.5)
    #expect(s.setEnabled(op: "velvia", true))
    #expect(s.newInstance(op: "exposure", duplicate: false))
    let work = Work { s.sync() }
    work.start()
    let limit = ContinuousClock.now + .seconds(60)
    while dte_test_has_queued(s.handle) != 0, ContinuousClock.now < limit { usleep(1000) }
    #expect(dte_test_has_queued(s.handle) == 0)
    #expect(s.get(op: "exposure", field: "exposure") == 2.5)
    #expect(s.modules().first { $0.op == "velvia" }?.enabled == true)
    // a newer one still wins
    s.set(op: "exposure", field: "exposure", value: 1.5)
    #expect(s.get(op: "exposure", field: "exposure") == 1.5)
    dte_test_hold_preview(s.handle, 0)
    #expect(work.ended())
    s.sync()
    #expect(s.get(op: "exposure", field: "exposure") == 1.5)
  }
}
