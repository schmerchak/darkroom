import CDTEngine
import Foundation
import Observation

/// photos the user put together, wherever their files are. the library keeps
/// one as a tag of darktable's, and so do the sidecars
public struct PhotoAlbum: Identifiable, Equatable, Sendable {
  /// the tag's, which no other album gets while the app runs
  public let id: Int
  public let name: String
  public let count: Int

  /// a name as it was typed, on one line and no longer than a sidecar can keep
  static func clean(_ typed: String) -> String {
    let line = String(String.UnicodeScalarView(typed.precomposedStringWithCanonicalMapping.unicodeScalars.map {
      // XML has no place for these
      $0.properties.generalCategory == .control || $0.properties.isNoncharacterCodePoint ? " " : $0
    }))
    return String(line.prefix(200)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// "Untitled Album", or with a number
  public static func newName(beside albums: [PhotoAlbum]) -> String {
    let names = Set(albums.map(\.name)), first = "Untitled Album"
    return names.contains(first) ? (2...).lazy.map { "\(first) \($0)" }.first { !names.contains($0) }! : first
  }
}

/// why nothing was changed
enum AlbumProblem: Error, Equatable {
  case notWritten, gone, taken

  init?(_ result: Int32) {
    switch Int(result) {
    case DTE_ALBUM_DONE: return nil
    case DTE_ALBUM_GONE: self = .gone
    case DTE_ALBUM_TAKEN: self = .taken
    default: self = .notWritten
    }
  }
}

/// what the library does with albums: the engine, but in tests. each is written
/// whole or not at all, and answers the photos it changed. from a worker
struct AlbumStore: Sendable {
  /// `id`: the one it had
  var make: @Sendable (_ name: String, _ id: Int?, _ photos: [Int]) throws(AlbumProblem) -> Int = { name, id, photos throws(AlbumProblem) in
    var album: Int32 = 0
    if let problem = AlbumProblem(dte_album_make(name, Int32(id ?? 0), photos.map(Int32.init), Int32(photos.count), &album)) { throw problem }
    return Int(album)
  }
  var rename: @Sendable (_ album: Int, _ name: String) throws(AlbumProblem) -> [Int] = { album, name throws(AlbumProblem) in
    try changed { dte_album_rename(Int32(album), name, &$0, &$1) }
  }
  var delete: @Sendable (_ album: Int) throws(AlbumProblem) -> [Int] = { album throws(AlbumProblem) in
    try changed { dte_album_delete(Int32(album), &$0, &$1) }
  }
  /// `isIn`: they are put in, or else taken out
  var change: @Sendable (_ album: Int, _ photos: [Int], _ isIn: Bool) throws(AlbumProblem) -> [Int] = { album, photos, isIn throws(AlbumProblem) in
    try changed { dte_album_change(Int32(album), photos.map(Int32.init), Int32(photos.count), isIn ? 1 : 0, &$0, &$1) }
  }
  /// a photo's, if the library has more. false: it could not be written
  var writeSidecar: @Sendable (_ photo: Int) -> Bool = { dte_photo_write_sidecar(Int32($0)) == 0 }

  private static func changed(_ work: (inout UnsafeMutablePointer<Int32>?, inout Int32) -> Int32) throws(AlbumProblem) -> [Int] {
    var photos: UnsafeMutablePointer<Int32>?, count: Int32 = 0
    let result = work(&photos, &count)
    defer { dte_free(photos) }
    if let problem = AlbumProblem(result) { throw problem }
    return UnsafeBufferPointer(start: photos, count: Int(count)).map(Int.init)
  }
}

/// makes albums, names and deletes them, and puts photos in and takes them out,
/// on a worker, one after another. each is a step of undo. the sidecars follow
/// by themselves: what the next change waits for is only the library
@MainActor @Observable
public final class PhotoAlbums {
  /// sidecars being written, where that takes longer than about a second
  public struct Progress: Equatable, Sendable {
    public let done: Int
    public let total: Int
    /// "Saving 12 of 300 photos…"
    public var summary: String { "Saving \(min(done + 1, total).formatted()) of \(total.photos)…" }
  }
  public private(set) var progress: Progress? { didSet { onProgress?(progress) } }
  @ObservationIgnored public var onProgress: ((Progress?) -> Void)?
  /// what could not be done, as a sentence. it stays until the next one
  public private(set) var trouble: String? { didSet { onTrouble?(trouble) } }
  @ObservationIgnored public var onTrouble: ((String?) -> Void)?
  @ObservationIgnored public var isRunning: Bool { line.isRunning || saving != nil }

  /// the window's
  @ObservationIgnored public weak var undoManager: UndoManager?
  /// photos are about to leave an album. true: they are out of sight already
  @ObservationIgnored public var onLeaving: ((_ photos: [Int], _ album: Int) -> Bool)?
  /// undo or redo was asked for
  @ObservationIgnored public var onReturning: (() -> Void)?
  /// a change is over. `left`: the photos are those out of sight since
  /// onLeaving. `isBack`: they came into an album by undo, or did not leave
  @ObservationIgnored public var onChange: ((_ photos: [Int], _ left: Bool, _ isBack: Bool) async -> Void)?

  /// an album, whichever number and name it has by now
  private final class Album {
    var id: Int?
    var name: String
    init(_ id: Int?, _ name: String) { (self.id, self.name) = (id, name) }
  }
  private enum Change {
    case make([Int]), delete, rename(String), put([Int]), take([Int])
  }
  private final class Step {
    let title: String
    let album: Album
    /// what undo does, or redo: that of what was done last
    var next: Change
    var isDone = false
    init(_ title: String, _ album: Album, _ change: Change) { (self.title, self.album, next) = (title, album, change) }
  }
  /// the undo manager does not keep them
  @ObservationIgnored private var steps: [Step] = []
  @ObservationIgnored private var known: [Int: Album] = [:]
  @ObservationIgnored private let line = SerialWork()
  /// whose sidecars are to be written
  @ObservationIgnored private var behind: [Int] = []
  @ObservationIgnored private var saving: Task<Void, Never>?
  /// whose sidecars could not be written, each time it was tried
  @ObservationIgnored public private(set) var unsaved: [Int] = []
  /// a disk may be busy for a moment
  static let saveAgainAfter: [Duration] = [.milliseconds(200), .seconds(1)]

  @ObservationIgnored private let store: AlbumStore
  @ObservationIgnored private let patience: Duration
  private static let queue = DispatchQueue(label: "photo-albums", qos: .userInitiated)
  private static let sidecars = DispatchQueue(label: "photo-albums.sidecars", qos: .utility)

  public convenience init() { self.init(store: AlbumStore(), patience: .seconds(1)) }
  init(store: AlbumStore, patience: Duration) { (self.store, self.patience) = (store, patience) }

  // MARK: the commands

  public static func newTitle(_ photos: Int) -> String {
    photos > 1 ? "New Album with \(photos.formatted()) Photos" : "New Album"
  }
  public nonisolated static func removeTitle(_ photos: Int) -> String {
    photos > 1 ? "Remove \(photos.formatted()) Photos from Album" : "Remove from Album"
  }

  /// without a name nothing is made
  public func make(_ name: String, with photos: [Int]) {
    let name = PhotoAlbum.clean(name)
    if !name.isEmpty { begin(Step("New Album", Album(nil, name), .make(photos))) }
  }

  public func rename(_ album: PhotoAlbum, to name: String) {
    let name = PhotoAlbum.clean(name)
    if !name.isEmpty, name != album.name { begin(Step("Rename Album", self.album(album), .rename(name))) }
  }

  public func delete(_ album: PhotoAlbum) { begin(Step("Delete Album", self.album(album), .delete)) }

  public func add(_ photos: [Int], to album: PhotoAlbum) {
    if !photos.isEmpty { begin(Step("Add to Album".undoing(photos.count), self.album(album), .put(photos))) }
  }

  /// the current one first
  public func remove(_ photos: [Int], from album: PhotoAlbum) {
    if !photos.isEmpty { begin(Step("Remove from Album".undoing(photos.count), self.album(album), .take(photos))) }
  }

  private func album(_ album: PhotoAlbum) -> Album {
    let one = known[album.id] ?? Album(album.id, album.name)
    known[album.id] = one
    return one
  }

  // MARK: doing and undoing

  private func begin(_ step: Step) {
    steps.append(step)
    go(step, isDone: true, isFirst: true)
  }

  private func go(_ step: Step, isDone: Bool, isFirst: Bool = false) {
    undoManager?.registerStep(step.title, with: step) { [weak self] _ in
      self?.onReturning?()
      self?.go(step, isDone: !isDone)
    }
    trouble = nil
    // at once, but if it depends on what is still being done
    var left: [Int] = []
    if case .take(let photos) = step.next, let album = step.album.id, !line.isRunning || isFirst {
      left = onLeaving?(photos, album) == true ? photos : []
    }
    line.add { [self] in
      // the last undo or redo may not have done it
      if step.isDone != isDone { await perform(step, isFirst: isFirst, left: left) } else if !left.isEmpty { await onChange?(left, true, true) }
    }
  }

  private func perform(_ step: Step, isFirst: Bool, left: [Int]) async {
    let album = step.album, store = store, change = step.next, id = album.id, name = album.name
    typealias Done = (id: Int?, photos: [Int])
    let result = await Self.queue.run { () -> Result<Done, AlbumProblem> in
      Result { () throws(AlbumProblem) -> Done in
        if case .make(let photos) = change { return (try store.make(name, id, photos), photos) }
        guard let id else { throw .gone }
        switch change {
        case .make: return (id, [])
        case .delete: return (id, try store.delete(id))
        case .rename(let name): return (id, try store.rename(id, name))
        case .put(let photos): return (id, try store.change(id, photos, true))
        case .take(let photos): return (id, try store.change(id, photos, false))
        }
      }
    }
    switch result {
    case .failure(let problem):
      trouble = Self.sentence(change, name, problem)
      if isFirst { forget(step) }
      await onChange?(left, !left.isEmpty, !left.isEmpty)
    case .success(let done):
      step.isDone.toggle()
      var isBack = false
      switch change {
      case .make:
        if let id = done.id { known[id] = album }
        album.id = done.id
        step.next = .delete
      case .delete: step.next = .make(done.photos)
      case .rename(let name):
        step.next = .rename(album.name)
        album.name = name
      case .put:
        step.next = .take(done.photos)
        isBack = !isFirst
      case .take: step.next = .put(done.photos)
      }
      // they were in it already: undo would do nothing
      if isFirst, done.photos.isEmpty {
        switch change {
        case .put, .take: forget(step)
        default: break
        }
      }
      save(done.photos)
      await onChange?(left.isEmpty ? done.photos : left, !left.isEmpty, isBack)
    }
  }

  private func forget(_ step: Step) {
    undoManager?.forget(step)
    steps.removeAll { $0 === step }
  }

  private static func sentence(_ change: Change, _ name: String, _ problem: AlbumProblem) -> String {
    let what = switch change {
    case .make: "“\(name)” wasn’t made."
    case .delete: "“\(name)” wasn’t deleted."
    case .rename: "“\(name)” wasn’t renamed."
    case .put: "Nothing was added to “\(name)”."
    case .take: "Nothing was removed from “\(name)”."
    }
    let why = switch problem {
    case .notWritten: "The library could not be written."
    case .gone: "The album no longer exists."
    case .taken: "There is already an album with that name."
    }
    return "\(what) \(why)"
  }

  // MARK: the sidecars

  private func save(_ photos: [Int]) {
    let waits = Set(behind)
    behind += photos.filter { !waits.contains($0) }
    guard saving == nil, !behind.isEmpty else { return }
    saving = Task {
      let start = ContinuousClock.now, write = store.writeSidecar
      var done = 0, failed: [Int] = [], pauses = Self.saveAgainAfter[...]
      while true {
        if behind.isEmpty {
          guard !failed.isEmpty, let pause = pauses.popFirst() else { break }
          try? await Task.sleep(for: pause)
          let waits = Set(behind)
          behind += failed.filter { !waits.contains($0) }
          failed = []
        }
        // a few at a time, as PhotoRemoving
        let some = behind.prefix(200).map(\.self)
        // taken out first: one changed while it is written is written again
        behind.removeFirst(some.count)
        let (written, bad) = await Self.sidecars.run {
          let began = ContinuousClock.now
          var written = 0, bad: [Int] = []
          while written < some.count, .now - began < .milliseconds(100) {
            if !autoreleasepool(invoking: { write(some[written]) }) { bad.append(some[written]) }
            written += 1
          }
          return (written, bad)
        }
        behind.insert(contentsOf: some.dropFirst(written), at: 0)
        done += written
        failed += bad
        let tried = Set(some.prefix(written))
        unsaved.removeAll { tried.contains($0) }
        if .now - start > patience, !behind.isEmpty { progress = Progress(done: done, total: done + behind.count) }
      }
      saving = nil
      // the library has it, and the photo's next change writes it
      if !failed.isEmpty {
        unsaved += failed
        trouble = "The library has the change, but the sidecar files of \(failed.count.photos) could not be written."
      }
      progress = nil
    }
  }

  /// those are tried once more
  public func saveAgain() {
    trouble = nil
    save(unsaved)
  }

  /// once everything asked for is done, and written
  public func finished() async {
    while isRunning {
      await line.finished()
      await saving?.value
    }
  }
}
