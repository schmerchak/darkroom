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
/// tried again after a pause or two, at flush(), and what the library did not
/// take also once it takes another. the next change does not wait for it: on a
/// disk that cannot be written there may be hundreds
public final class LibraryWriter<Change: LibraryChange>: @unchecked Sendable {
  private let write: @Sendable (Change) -> LibraryWrite
  private let queue = DispatchQueue(label: "darkroom.library", qos: .userInitiated)
  // the queue's
  private var pending: [(change: Change, batch: Int, isInLibrary: Bool)] = []
  private var batches = 0
  /// a disk may be busy for a moment
  private let pauses: [DispatchTimeInterval]
  private var onTried: (@MainActor (Bool) -> Void)?
  /// changes asked for that were not tried yet
  private let waiting = Mutex(0)

  init(pauses: [DispatchTimeInterval] = [.milliseconds(200), .seconds(1)], _ write: @escaping @Sendable (Change) -> LibraryWrite) {
    (self.pauses, self.write) = (pauses, write)
  }

  /// from now on told, each time something was tried, whether the library has
  /// everything
  public func tell(_ onTried: @escaping @MainActor (Bool) -> Void) { queue.async { self.onTried = onTried } }

  /// `done`: on the queue, once it was tried
  public func set(_ change: Change, done: (@Sendable () -> Void)? = nil) { set([change], done: done) }

  /// many at once are told of once
  func set(_ changes: [Change], done: (@Sendable () -> Void)? = nil) {
    waiting.withLock { $0 += 1 }
    queue.async { [self] in
      pending.removeAll { old in changes.contains { $0.replaces(old.change) } }
      batches += 1
      let batch = batches
      pending += changes.map { ($0, batch, false) }
      tryPending { $0 == batch }
      tryAgain(batch, after: pauses[...])
      waiting.withLock { $0 -= 1 }
      done?()
    }
  }

  /// something set was not tried yet
  var isWriting: Bool { waiting.withLock { $0 > 0 } }

  /// on the queue, once everything set before was tried: with what the library
  /// did not take
  func after(_ work: @escaping @Sendable ([Change]) -> Void) { queue.async { [self] in work(failed) } }

  /// once everything set before was tried: whether the library has it all. it
  /// tries nothing again
  func tried() async -> Bool { await withCheckedContinuation { done in after { done.resume(returning: $0.isEmpty) } } }

  /// what the library did not take. it waits for what is being written
  public var unwritten: [Change] { queue.sync { failed } }

  /// tries everything set, and returns whether the library has it all now. a
  /// sidecar may not
  @discardableResult public func flush() -> Bool {
    queue.sync {
      tryPending { _ in true }
      return failed.isEmpty
    }
  }

  private var failed: [Change] { pending.filter { !$0.isInLibrary }.map(\.change) }

  private func tryPending(_ isWanted: (_ batch: Int) -> Bool) {
    guard pending.contains(where: { isWanted($0.batch) }) else { return }
    var results: [LibraryWrite] = []
    func tryAll(while goesOn: (LibraryWrite) -> Bool = { _ in true }, where isWanted: (Int, Bool) -> Bool) {
      var isOver = false
      pending = pending.compactMap {
        guard !isOver, isWanted($0.batch, $0.isInLibrary) else { return $0 }
        let result = write($0.change)
        results.append(result)
        isOver = !goesOn(result)
        return result == .whole ? nil : ($0.change, $0.batch, result == .notInSidecar)
      }
    }
    tryAll { batch, _ in isWanted(batch) }
    let isWritable = results.contains(.whole)
    // the library can be written again
    if results.contains(where: { $0 != .failed }) { tryAll { batch, isInLibrary in !isInLibrary && !isWanted(batch) } }
    // so may the other sidecars: the first tells, as they can be on another disk
    if isWritable { tryAll(while: { $0 == .whole }) { batch, isInLibrary in isInLibrary && !isWanted(batch) } }
    guard let onTried else { return }
    let isInLibrary = failed.isEmpty
    // in order, unlike tasks
    DispatchQueue.main.async { MainActor.assumeIsolated { onTried(isInLibrary) } }
  }

  /// each has tries of its own: were all tried again after each change, they
  /// would keep the disk busy for as long as photos are culled
  private func tryAgain(_ batch: Int, after pauses: ArraySlice<DispatchTimeInterval>) {
    guard let pause = pauses.first, pending.contains(where: { $0.batch == batch }) else { return }
    queue.asyncAfter(deadline: .now() + pause) { [weak self] in
      self?.tryPending { $0 == batch }
      self?.tryAgain(batch, after: pauses.dropFirst())
    }
  }
}
