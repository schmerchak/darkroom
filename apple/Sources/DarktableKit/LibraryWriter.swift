import Foundation
import Synchronization

/// something the library and a sidecar are to hold
public protocol LibraryChange: Sendable {
  /// written after `other`, it leaves nothing of it
  func replaces(_ other: Self) -> Bool
}

/// what became of a change that was to be written
public enum LibraryWrite: Sendable {
  case whole
  /// the sidecar lacks it. or no photo is there to have it
  case notInSidecar
  case failed

  /// as dte_session_save() answers
  init(_ result: Int32) { self = result == 0 ? .whole : result == 1 ? .failed : .notInSidecar }
}

/// writes changes to the library and the sidecars as they are made, in
/// order and off the main thread. what could not be written stays, and is
/// tried again with the next change and at flush()
public final class LibraryWriter<Change: LibraryChange>: @unchecked Sendable {
  private let write: @Sendable (Change) -> LibraryWrite
  private let queue = DispatchQueue(label: "darkroom.library", qos: .userInitiated)
  // the queue's
  private var pending: [(change: Change, isInLibrary: Bool)] = []
  private var onTried: (@MainActor (Bool) -> Void)?
  /// changes asked for that were not tried yet
  private let waiting = Mutex(0)

  init(_ write: @escaping @Sendable (Change) -> LibraryWrite) { self.write = write }

  /// from now on told, each time something was tried, whether the library has
  /// everything
  public func tell(_ onTried: @escaping @MainActor (Bool) -> Void) { queue.async { self.onTried = onTried } }

  /// `done`: on the queue, once it was tried
  public func set(_ change: Change, done: (@Sendable () -> Void)? = nil) { set([change], done: done) }

  /// many at once are tried once each: on a disk that cannot be written, one
  /// after the other would try all before it again
  func set(_ changes: [Change], done: (@Sendable () -> Void)? = nil) {
    waiting.withLock { $0 += 1 }
    queue.async { [self] in
      pending.removeAll { old in changes.contains { $0.replaces(old.change) } }
      pending += changes.map { ($0, false) }
      tryPending()
      waiting.withLock { $0 -= 1 }
      done?()
    }
  }

  /// something set was not tried yet
  var isWriting: Bool { waiting.withLock { $0 > 0 } }

  /// on the queue, once everything set before was tried: with what the library
  /// did not take
  func after(_ work: @escaping @Sendable ([Change]) -> Void) { queue.async { [self] in work(failed) } }

  /// what the library did not take. it waits for what is being written
  public var unwritten: [Change] { queue.sync { failed } }

  /// tries everything set, and returns whether the library has it all now. a
  /// sidecar may not
  @discardableResult public func flush() -> Bool {
    queue.sync {
      tryPending()
      return failed.isEmpty
    }
  }

  private var failed: [Change] { pending.filter { !$0.isInLibrary }.map(\.change) }

  private func tryPending() {
    guard !pending.isEmpty else { return }
    pending = pending.compactMap {
      let result = write($0.change)
      return result == .whole ? nil : ($0.change, result == .notInSidecar)
    }
    guard let onTried else { return }
    let isInLibrary = failed.isEmpty
    // in order, unlike tasks
    DispatchQueue.main.async { MainActor.assumeIsolated { onTried(isInLibrary) } }
  }
}
