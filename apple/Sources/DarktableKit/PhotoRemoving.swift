import Foundation
import Observation
import Synchronization

/// takes photos out of the library, to the Trash or leaving their files, and
/// brings them back with undo: on a worker, one after another, and what is
/// asked for meanwhile after that
@MainActor @Observable
public final class PhotoRemoving {
  public enum Kind: Sendable {
    case trash, library

    /// the command's name, and the undo step's
    public func title(_ photos: Int) -> String {
      switch self {
      case .trash: photos > 1 ? "Move \(photos.formatted()) Photos to Trash" : "Move to Trash"
      case .library: photos > 1 ? "Remove \(photos.formatted()) Photos from Library" : "Remove from Library"
      }
    }
    var undoName: String { self == .trash ? "Move to Trash" : "Remove from Library" }
  }

  public struct Progress: Equatable, Sendable {
    public let kind: Kind
    /// they come back
    public let isBack: Bool
    public var done: Int
    public let total: Int
  }
  /// what could not be done, for one that asked for `total`
  public struct Trouble: Equatable, Sendable {
    public let kind: Kind
    public let isBack: Bool
    public let total: Int
    public let failures: [FileFailure]
    /// those that can be removed all the same: only the library has their edits
    var losing: [Int: String] = [:]
    public var canGoOn: Bool { !losing.isEmpty }
  }

  /// what takes longer than about a second
  public private(set) var progress: Progress? { didSet { onProgress?(progress) } }
  @ObservationIgnored public var onProgress: ((Progress?) -> Void)?
  /// it stays until the next one
  public private(set) var trouble: Trouble? { didSet { onTrouble?(trouble) } }
  @ObservationIgnored public var onTrouble: ((Trouble?) -> Void)?
  public var isRunning: Bool { line.isRunning }

  /// the window's
  @ObservationIgnored public weak var undoManager: UndoManager?
  /// what has to be over before the library lets go of these: edits being
  /// saved, and the like. answers those that stay, as the library does not take
  /// what was done with them
  @ObservationIgnored public var prepare: ((_ photos: [Int], Kind) async -> Set<Int>)?
  /// they are about to go, the current one first
  @ObservationIgnored public var onLeaving: (([Int]) -> Void)?
  /// undo was asked for
  @ObservationIgnored public var onReturning: (() -> Void)?
  /// it is done. `stayed`: those of them that did not go, or did not come back
  @ObservationIgnored public var onOut: ((_ photos: [Int], _ stayed: [Int]) async -> Void)?
  @ObservationIgnored public var onBack: ((_ photos: [Int], _ stayed: [Int]) async -> Void)?

  /// one command, for undo and redo
  private final class Step {
    let kind: Kind
    let photos: [Int]
    let names: [Int: String]
    /// also those whose edits only the library has
    let anyway: Bool
    /// what is out now, in the order it went
    var out: [RemovedPhoto] = []
    /// undone, or stopped, on the way: the rest stays
    let isStopped = Flag()

    init(_ kind: Kind, _ photos: [Int], _ names: [Int: String], anyway: Bool) {
      (self.kind, self.photos, self.names, self.anyway) = (kind, photos, names, anyway)
    }
  }
  /// the undo manager does not keep them
  @ObservationIgnored private var steps: [Step] = []
  @ObservationIgnored private let line = SerialWork()
  @ObservationIgnored private var running: Step?

  @ObservationIgnored private let trash: TrashCan
  @ObservationIgnored private let patience: Duration
  @ObservationIgnored private let takeOut: @Sendable (Int, TrashCan?, Bool) throws(RemovalProblem) -> RemovedPhoto?
  @ObservationIgnored private let putBack: @Sendable (RemovedPhoto) throws(RemovalProblem) -> FileFailure?
  private static let queue = DispatchQueue(label: "photo-removing", qos: .userInitiated)

  public convenience init(trash: TrashCan) {
    self.init(trash: trash, patience: .seconds(1), takeOut: PhotoRemoval.takeOut, putBack: PhotoRemoval.putBack)
  }

  init(trash: TrashCan, patience: Duration, takeOut: @escaping @Sendable (Int, TrashCan?, Bool) throws(RemovalProblem) -> RemovedPhoto?,
       putBack: @escaping @Sendable (RemovedPhoto) throws(RemovalProblem) -> FileFailure?) {
    (self.trash, self.patience, self.takeOut, self.putBack) = (trash, patience, takeOut, putBack)
  }

  /// the photos by their ids, the current one first, and what they are called.
  /// it is a step of undo from now on, whichever the steps after it are
  public func remove(_ photos: [Int], _ kind: Kind, names: [Int: String]) {
    guard !photos.isEmpty else { return }
    begin(Step(kind, photos, names, anyway: false))
  }

  /// what stayed as its edits would be lost: undo has them until the app ends
  public func removeAnyway() {
    guard let trouble, trouble.canGoOn else { return }
    begin(Step(.library, trouble.losing.keys.sorted(), trouble.losing, anyway: true))
  }

  private func begin(_ step: Step) {
    steps.append(step)
    remove(step)
  }

  private func remove(_ step: Step) {
    step.isStopped.value = false
    register(step) { $0.bringBack(step) }
    trouble = nil
    onLeaving?(step.photos)
    enqueue(step) { [self] in
      let unsaved = await prepare?(step.photos, step.kind) ?? []
      let (trash, takeOut, anyway) = (step.kind == .trash ? trash : nil, takeOut, step.anyway)
      var out: [RemovedPhoto] = [], failures: [FileFailure] = [], stayed: [Int] = [], losing: [Int: String] = [:]
      let known = Set(step.out.flatMap(\.photos))
      await work(step, isBack: false, step.photos.filter { !known.contains($0) }) { photo in
        Result { () throws(RemovalProblem) in
          if unsaved.contains(photo) { throw .library }
          return try takeOut(photo, trash, anyway)
        }
      } each: { photo, result in
        switch result {
        case .success(let removed): if let removed { out.append(removed) }
        case .failure(let problem):
          failures.append(FileFailure(path: step.names[photo] ?? "", reason: problem.reason))
          stayed.append(photo)
          if problem.losesEdits, step.kind == .library { losing[photo] = step.names[photo] ?? "" }
        case nil: stayed.append(photo)
        }
      }
      step.out += out
      tell(step, isBack: false, failures, losing: losing)
      await onOut?(step.photos, stayed)
      // it did nothing, and undo would do nothing
      if step.out.isEmpty, line.waiting == 1 {
        undoManager?.forget(step)
        steps.removeAll { $0 === step }
      }
    }
  }

  private func bringBack(_ step: Step) {
    step.isStopped.value = true
    register(step) { $0.remove(step) }
    trouble = nil
    onReturning?()
    enqueue(step) { [self] in
      let putBack = putBack
      var left: [RemovedPhoto] = [], failures: [FileFailure] = []
      // the last first: each finds the library as it left it
      await work(step, isBack: true, step.out.reversed()) { removed in
        Result { () throws(RemovalProblem) in try putBack(removed) }
      } each: { removed, result in
        switch result {
        case .success(let lost): if let lost { failures.append(lost) }
        case .failure(let problem):
          failures.append(FileFailure(path: removed.path, reason: problem.reason))
          left.insert(removed, at: 0)
        case nil: left.insert(removed, at: 0)
        }
      }
      step.out = left
      tell(step, isBack: true, failures.reversed())
      await onBack?(step.photos, left.flatMap(\.photos))
    }
  }

  private func register(_ step: Step, _ back: @escaping @MainActor (PhotoRemoving) -> Void) {
    undoManager?.registerStep(step.kind.undoName.undoing(step.photos.count), with: step) { [weak self] _ in
      if let self { back(self) }
    }
  }

  private func enqueue(_ step: Step, _ run: @escaping @MainActor () async -> Void) {
    line.add { [self] in
      running = step
      await run()
      running = nil
    }
  }

  /// one after another off the main thread. nil: it was stopped before that
  private func work<Item: Sendable, Done: Sendable>(_ step: Step, isBack: Bool, _ items: [Item], _ one: @escaping @Sendable (Item) -> Done,
                                                    each: (Item, Done?) -> Void) async {
    let start = ContinuousClock.now, stopped = step.isStopped
    var done = 0
    // a few at a time: the main thread hears of each few
    while done < items.count {
      let from = done
      let some = await Self.queue.run { () -> [Done] in
        var some: [Done] = []
        let began = ContinuousClock.now
        while from + some.count < items.count, isBack || !stopped.value, .now - began < .milliseconds(100) {
          some.append(autoreleasepool { one(items[from + some.count]) })
        }
        return some
      }
      for (i, result) in some.enumerated() { each(items[from + i], result) }
      done += some.count
      if some.isEmpty { break }
      if .now - start > patience, done < items.count {
        progress = Progress(kind: step.kind, isBack: isBack, done: done, total: items.count)
      }
    }
    for item in items[done...] { each(item, nil) }
  }

  private func tell(_ step: Step, isBack: Bool, _ failures: [FileFailure], losing: [Int: String] = [:]) {
    if !failures.isEmpty { trouble = Trouble(kind: step.kind, isBack: isBack, total: step.photos.count, failures: failures, losing: losing) }
    progress = nil
  }

  /// what is out by now stays out, and undo brings it back
  public func stop() { running?.isStopped.value = true }

  /// once nothing is on its way out or back
  public func finished() async { await line.finished() }
}

extension PhotoRemoving.Progress {
  /// "Moving 120 of 1,000 to the Trash…"
  public var summary: String {
    let what = "\(min(done + 1, total).formatted()) of \(total.formatted())"
    return isBack ? "Bringing back \(what)…" : kind == .trash ? "Moving \(what) to the Trash…" : "Removing \(what) from the library…"
  }
}

extension PhotoRemoving.Trouble {
  /// "3 of 12 photos weren’t moved to the Trash."
  public var summary: String {
    let what = isBack ? "brought back" : kind == .trash ? "moved to the Trash" : "removed from the library"
    if total == 1, let one = failures.first { return "“\(one.name)” wasn’t \(what). \(one.reason)" }
    return "\(failures.count.formatted()) of \(total.photos) \(failures.count == 1 ? "wasn’t" : "weren’t") \(what)."
  }
}

/// set on the main thread and read on a worker
final class Flag: Sendable {
  private let set = Mutex(false)
  var value: Bool {
    get { set.withLock { $0 } }
    set { set.withLock { $0 = newValue } }
  }
}
