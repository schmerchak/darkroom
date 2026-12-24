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
}
