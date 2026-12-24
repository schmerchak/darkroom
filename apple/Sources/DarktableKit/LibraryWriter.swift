import Foundation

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

  /// `isInLibrary`: asked of a change that `write` could not write whole
  init(_ write: @escaping @Sendable (Change) -> Bool, isInLibrary: @escaping @Sendable (Change) -> Bool = { _ in false }) {
    (self.write, self.isInLibrary) = (write, isInLibrary)
  }

  /// `done`: on the queue, once it was tried
  public func set(_ change: Change, done: (@Sendable () -> Void)? = nil) {
    queue.async { [self] in
      pending.removeAll { change.replaces($0) }
      pending.append(change)
      tryPending()
      done?()
    }
  }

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
