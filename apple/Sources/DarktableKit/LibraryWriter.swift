import Foundation
import Synchronization

/// something the library and a sidecar are to hold
public protocol LibraryChange: Sendable {
  /// written after `other`, it leaves nothing of it
  func replaces(_ other: Self) -> Bool
}

/// writes changes to the library and the sidecars as they are made, in
/// order and off the main thread. what could not be written stays, and is
/// tried again with the next change and at flush()
public final class LibraryWriter<Change: LibraryChange>: @unchecked Sendable {
  private let write: @Sendable (Change) -> Bool
  private let isInLibrary: @Sendable (Change) -> Bool
  private let queue = DispatchQueue(label: "darkroom.library", qos: .userInitiated)
  // the queue's
  private var pending: [Change] = []
  /// changes asked for that were not tried yet
  private let waiting = Mutex(0)

  /// `isInLibrary`: asked of a change that `write` could not write whole
  init(_ write: @escaping @Sendable (Change) -> Bool, isInLibrary: @escaping @Sendable (Change) -> Bool = { _ in false }) {
    (self.write, self.isInLibrary) = (write, isInLibrary)
  }

  /// `done`: on the queue, once it was tried
  public func set(_ change: Change, done: (@Sendable () -> Void)? = nil) { set([change], done: done) }

  /// many at once are tried once each: on a disk that cannot be written, one
  /// after the other would try all before it again
  func set(_ changes: [Change], done: (@Sendable () -> Void)? = nil) {
    waiting.withLock { $0 += 1 }
    queue.async { [self] in
      pending.removeAll { old in changes.contains { $0.replaces(old) } }
      pending += changes
      tryPending()
      waiting.withLock { $0 -= 1 }
      done?()
    }
  }

  /// something set was not tried yet
  var isWriting: Bool { waiting.withLock { $0 > 0 } }

  /// on the queue, once everything set before was tried
  func after(_ work: @escaping @Sendable () -> Void) { queue.async(execute: work) }

  /// returns once everything set was tried
  public func flush() { queue.sync { tryPending() } }

  /// flush(), and whether the library has everything now. a sidecar may not
  public func flushToLibrary() -> Bool {
    queue.sync {
      tryPending()
      return pending.allSatisfy(isInLibrary)
    }
  }

  private func tryPending() { pending = pending.filter { !write($0) } }
}
