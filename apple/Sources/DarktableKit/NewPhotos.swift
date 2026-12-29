import Darwin
import Foundation
import Synchronization

/// adds what is new in the sidebar's folders, one look at a time on a worker.
/// it says nothing of a look that finds nothing
@MainActor public final class NewPhotos {
  /// photos are in the library, some at a time
  public var onAdded: (([Int]) -> Void)?
  /// a look is over that added some
  public var onFinished: ((AddReport) -> Void)?
  /// what goes before, such as what the user adds: once it is over
  public var hold: (() async -> Void)?

  private let saved: SavedFolders
  private let guarded: GuardedFolders
  private let own: String
  private let settle: Duration
  private let known: @Sendable (FolderKeys) -> Set<String>
  private let add: @Sendable (String) -> AddOutcome
  private static let queue = DispatchQueue(label: "new-photos", qos: .utility)

  /// a folder's path, or nil for all
  private struct Wish: Equatable {
    let path: String?
    let asks: Bool
  }
  private var wishes: [Wish] = []
  private var worker: Task<Void, Never>?
  private var later: Task<Void, Never>?
  private struct State {
    var isStopped = false
    /// a disk may not answer, and nobody is to wait for that
    var isLooking = false
  }
  private final class Shared: Sendable { let state = Mutex(State()) }
  private let shared = Shared()

  public convenience init(_ saved: SavedFolders) {
    self.init(saved, guarded: .current(), known: PhotoLibrary.fileKeys, add: PhotoLibrary.add)
  }

  init(_ saved: SavedFolders, guarded: GuardedFolders, settle: Duration = .seconds(2), known: @escaping @Sendable (FolderKeys) -> Set<String>,
       add: @escaping @Sendable (String) -> AddOutcome) {
    (self.saved, self.guarded, self.settle, self.known, self.add) = (saved, guarded, settle, known, add)
    own = saved.directory.path
  }

  /// - path: one of the sidebar's folders; nil: all
  /// - asks: the user is there to answer, should macOS ask about the folder
  public func look(in path: String? = nil, asks: Bool = false) {
    guard !isStopped else { return }
    let wish = Wish(path: path, asks: asks)
    if !wishes.contains(wish) { wishes.append(wish) }
    guard worker == nil else { return }
    worker = Task {
      while !wishes.isEmpty {
        // the user's first
        let now = wishes.sorted { $0.asks && !$1.asks }
        wishes = []
        await run(now)
      }
      worker = nil
    }
  }

  public var isRunning: Bool { worker != nil }
  private var isStopped: Bool { shared.state.withLock { $0.isStopped } }

  /// the app quits. a look that is cut short is done over the next time
  public func stop() {
    shared.state.withLock { $0.isStopped = true }
    later?.cancel()
    // it does not wait for files to settle
    worker?.cancel()
    wishes = []
  }

  /// once nothing is being added
  public func finished() async {
    while isRunning, !shared.state.withLock({ $0.isStopped && $0.isLooking }) { try? await Task.sleep(for: .milliseconds(20)) }
  }

  private func run(_ wishes: [Wish]) async {
    let (files, revision) = await Self.queue.run { [saved, guarded, own, known, shared] in
      Self.find(wishes, saved, guarded, own, known, shared)
    }
    var waiting = files, revisions = revision, rounds = 0
    var report = AddReport(), unreadable: [FolderLook.File] = []
    (report.began, report.wasFound) = (.now, true)
    var isLibraryClosed = false
    while !waiting.isEmpty, !isStopped, !isLibraryClosed, rounds < (self.wishes.isEmpty ? 30 : 3) {
      rounds += 1
      try? await Task.sleep(for: settle)
      let looked = waiting
      var (settled, growing) = await Self.queue.run { Self.settled(looked) }
      waiting = growing
      growing = []
      while !settled.isEmpty, !isStopped, !isLibraryClosed {
        await hold?()
        let (these, was) = (settled, revisions)
        let done = await Self.queue.run { [saved, add, shared] in Self.addSome(these, saved, was, add, shared) }
        (settled, revisions) = (done.rest, done.revision)
        for (file, outcome) in done.outcomes {
          if case .failed(let reason) = outcome {
            if reason == PhotoLibrary.notWritten { isLibraryClosed = true } else { unreadable.append(file) }
          } else {
            report.note(outcome, of: file.path)
          }
        }
        let added = done.outcomes.compactMap { if case .added(let photo, _) = $0.1 { photo } else { nil } }
        if !added.isEmpty { onAdded?(added) }
      }
    }
    if !unreadable.isEmpty { await Self.queue.run { [saved, unreadable] in saved.note(unreadable: unreadable) } }
    if !waiting.isEmpty, !isStopped, !isLibraryClosed {
      // still being copied
      later?.cancel()
      later = Task {
        try? await Task.sleep(for: .seconds(30))
        if !Task.isCancelled { look() }
      }
    }
    report.ended = .now
    if !report.added.isEmpty { onFinished?(report) }
  }

  private nonisolated static func find(_ wishes: [Wish], _ saved: SavedFolders, _ guarded: GuardedFolders, _ own: String,
                                       _ known: (FolderKeys) -> Set<String>, _ shared: Shared) -> ([FolderLook.File], Int) {
    guard shared.state.withLock({ $0.isLooking = !$0.isStopped; return $0.isLooking }) else { return ([], 0) }
    let content = saved.change { $0 }, keys = FolderKeys()
    let places = wishes.flatMap { wish in
      content.places.filter { wish.path == nil || $0.path == wish.path }.map { FolderLook.Place(path: $0.path, asks: wish.asks) }
    }
    let look = FolderLook(in: places, keys: keys, guarded: guarded, allowed: content.allowed, own: own) { shared.state.withLock { $0.isStopped } }
    // from here on it is waited for
    let goesOn = shared.state.withLock {
      $0.isLooking = false
      return !$0.isStopped
    }
    guard goesOn, let look else { return ([], 0) }
    // from before, so that no change of the user's is missed
    let revision = saved.revision
    let files = saved.judge(look, known: known(keys), keys: keys, identity: guarded.identity)
    return (files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }, revision)
  }

  /// those that are whole, and those that were still being written, as they are
  /// now. one that is gone, empty or not to be read is left for another look
  private nonisolated static func settled(_ files: [FolderLook.File]) -> ([FolderLook.File], [FolderLook.File]) {
    var whole: [FolderLook.File] = [], growing: [FolderLook.File] = []
    for var file in files {
      guard let now = FileID(file.path) else { continue }
      if now != file.file {
        file.file = now
        growing.append(file)
      } else if now.size > 0, access(file.path, R_OK) == 0 {
        whole.append(file)
      }
    }
    return (whole, growing)
  }

  private struct Some: Sendable {
    var outcomes: [(FolderLook.File, AddOutcome)] = []
    var rest: [FolderLook.File]
    var revision: Int
  }
  private nonisolated static func addSome(_ files: [FolderLook.File], _ saved: SavedFolders, _ revision: Int, _ add: (String) -> AddOutcome,
                                          _ shared: Shared) -> Some {
    var some = Some(rest: files, revision: saved.revision)
    if some.revision != revision { some.rest = saved.stillWanted(files) }
    let began = ContinuousClock.now
    while !some.rest.isEmpty, .now - began < .milliseconds(100), !shared.state.withLock({ $0.isStopped }) {
      let file = some.rest.removeFirst()
      let outcome = autoreleasepool { add(file.path) }
      // gone meanwhile: nothing to tell
      if case .failed = outcome, FileID(file.path) == nil { continue }
      some.outcomes.append((file, outcome))
      if outcome == .failed(PhotoLibrary.notWritten) { break }
    }
    return some
  }
}
