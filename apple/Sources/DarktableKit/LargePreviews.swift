import CDTEngine
import Foundation
import Metal
import Synchronization

/// where large previews come from. every call is on a worker, but stop()
protocol LargePreviewMaker: Sendable {
  func load(photo: Int) -> LoadedPreview
  /// one of the photo as the library has it, kept on disk: of `frame`, which
  /// shows it so, or rendered. nothing if there is one, or for a photo without
  /// an edit unless `always`
  func make(photo: Int, frame: MTLTexture?, always: Bool) -> MadePreview
  /// ends a render that runs, and lets none begin until it is called with
  /// false. does not wait
  func stop(_ stop: Bool)
}

enum LoadedPreview {
  case ready(LargePreview)
  /// it has to be made first
  case notMade
  /// the photo has none, and cannot have one
  case failed
}

enum MadePreview { case kept, notNeeded, stopped, failed }

/// pictures that fill the window, for the photo shown next until it has
/// rendered: darktable's render from the disk, or, for a photo without an
/// edit that has none, the picture its camera left. those around the open
/// photo wait in memory. they are made one at a time, once neither the canvas
/// nor a thumbnail has work, and stop when the canvas has. nothing here
/// waits: every call is for the main thread
///
///     previews.want(near: ids)                    // to have in memory
///     previews.preview(of: id)                    // nil until onReady
///     previews.left(id, showing: frame, edited:)  // the photo is left...
///     previews.saved(id, frame: frame)            // ...and its edit saved
///     previews.make(ids)                          // of new photos (L10)
public final class LargePreviews: @unchecked Sendable {
  private struct Kept {
    let preview: LargePreview
    var used: Int
  }
  private struct Job {
    let photo: Int
    /// what the canvas showed, as of `change`
    var frame: MTLTexture?
    let change: Int?
  }

  /// a photo's picture is there. on the main thread
  @MainActor public var onReady: (@MainActor (Int) -> Void)?

  private let maker: any LargePreviewMaker
  private let memoryLimit: Int
  private let workers: Int
  private let quiet: Duration
  private let loadQueue = DispatchQueue(label: "previews", qos: .utility, attributes: .concurrent)
  private let makeQueue = DispatchQueue(label: "previews.make", qos: .utility)

  private let lock = NSLock()
  // the lock's
  private var shown: Int?
  /// what is wanted, first to last
  private var wanted: [Int] = []
  private var kept: [Int: Kept] = [:]
  private var keptBytes = 0
  private var clock = 0
  /// counts a photo's changes
  private var changes: [Int: Int] = [:]
  /// changed, and the library does not know yet: what it has is older
  private var unsaved: Set<Int> = []
  private var loading: Set<Int> = []
  /// to be had only by making them, or not at all
  private var notMade: Set<Int> = []
  private var failed: Set<Int> = []
  /// to make: of photos left, the last first; then those wanted; then these
  private var jobs: [Job] = []
  private var queued: [Int] = []
  private var queuedSet: Set<Int> = []
  private var making: Int?
  private var canvasBusy = false
  private var othersWork = false
  /// the canvas has had nothing to do for `quiet`
  private var isQuiet = true
  private var quietSerial = 0

  /// of the library's photos, kept on disk in `directory`. nil without a GPU
  public convenience init?(directory: URL, device: MTLDevice, diskLimit: Int = 10 << 30, memoryLimit: Int = 384 << 20) {
    guard let codec = PreviewCodec(device: device) else { return nil }
    self.init(maker: LibraryPreviews(store: ThumbnailStore(directory: directory, limit: diskLimit, type: "heic"), codec: codec),
              memoryLimit: memoryLimit)
  }

  /// `quiet`: a slider being dragged leaves the canvas nothing to do for a
  /// moment between two frames, and a photo stepped past does too
  init(maker: any LargePreviewMaker, memoryLimit: Int = 384 << 20, workers: Int = 3, quiet: Duration = .seconds(1)) {
    (self.maker, self.memoryLimit, self.workers, self.quiet) = (maker, memoryLimit, workers, quiet)
  }

  /// the photo shown, if it has not rendered, and those to have ready,
  /// nearest first, in place of what was wanted before
  public func want(_ photo: Int?, near: [Int]) {
    lock.withLock {
      shown = photo
      wanted = (photo.map { [$0] } ?? []) + near.filter { $0 != photo }
      start()
    }
  }

  public func preview(of photo: Int) -> LargePreview? {
    lock.withLock {
      clock += 1
      kept[photo]?.used = clock
      return kept[photo]?.preview
    }
  }

  /// an edit of the photo is still being saved: whatever was made of it is
  /// older
  public func isUnsaved(_ photo: Int) -> Bool { lock.withLock { unsaved.contains(photo) } }

  /// the photo is left. `frame` shows its edit as it is now; nil if the canvas
  /// had not come to it. one that was changed has no other until saved()
  public func left(_ photo: Int, showing frame: LargePreview?, edited: Bool) {
    lock.withLock {
      if edited {
        // saved() asks for it again
        jobs.removeAll { $0.photo == photo }
        changes[photo, default: 0] += 1
        unsaved.insert(photo)
        forget(photo)
      }
      if let frame { keep(frame, as: photo) }
    }
  }

  /// the library has the edit of a photo that was left, or that is open:
  /// `frame` shows it, if it is large enough to be kept
  public func saved(_ photo: Int, frame: MTLTexture?) {
    lock.withLock {
      unsaved.remove(photo)
      jobs.removeAll { $0.photo == photo }
      jobs.append(Job(photo: photo, frame: frame, change: changes[photo]))
      // a frame is up to 120 MB
      for i in jobs.indices.dropLast(2) { jobs[i].frame = nil }
      start()
    }
  }

  /// the open photo's edit was saved, and goes on: nothing made before shows it
  public func changed(_ photo: Int) {
    lock.withLock {
      changes[photo, default: 0] += 1
      forget(photo)
      start()
    }
  }

  /// a disk was connected, or taken off: photos that could not be read are
  /// tried again
  public func retryFailed() {
    lock.withLock {
      failed = []
      start()
    }
  }

  /// makes them of darktable's render, edited or not, after everything else:
  /// for new photos. one that has its own is passed over
  public func make(_ photos: [Int]) {
    lock.withLock {
      for photo in photos where queuedSet.insert(photo).inserted { queued.append(photo) }
      start()
    }
  }

  /// for test scripts: nothing is in memory, as after a launch
  public func forgetAll() {
    lock.withLock {
      for photo in kept.keys where photo != shown { forget(photo) }
    }
  }

  /// photos given to make() that have not been made
  public var remaining: Int { lock.withLock { queuedSet.count } }

  /// none is made while it is, and a second longer
  public var isCanvasBusy: Bool {
    get { lock.withLock { canvasBusy } }
    set {
      lock.withLock {
        guard newValue != canvasBusy else { return }
        canvasBusy = newValue
        isQuiet = false
        quietSerial += 1
        if newValue { return maker.stop(true) }
        let serial = quietSerial
        makeQueue.asyncAfter(deadline: .now() + .nanoseconds(Int(quiet / .nanoseconds(1)))) { [weak self] in
          self?.lock.withLock {
            guard let self, self.quietSerial == serial else { return }
            self.isQuiet = true
            self.start()
          }
        }
      }
    }
  }

  /// thumbnails are being made: they go first
  public var areThumbnailsWorking: Bool {
    get { lock.withLock { othersWork } }
    set {
      lock.withLock {
        othersWork = newValue
        start()
      }
    }
  }

  // MARK: with the lock held

  private func forget(_ photo: Int) {
    if let old = kept.removeValue(forKey: photo) { keptBytes -= old.preview.bytes }
    notMade.remove(photo)
    failed.remove(photo)
  }

  private func start() {
    for photo in wanted where loading.count < workers {
      guard kept[photo] == nil, !loading.contains(photo), !unsaved.contains(photo), !notMade.contains(photo),
            !failed.contains(photo) else { continue }
      load(photo)
    }
    guard making == nil, !canvasBusy, isQuiet, !othersWork else { return }
    if let job = jobs.popLast() {
      make(job, always: false)
    } else if let photo = wanted.first(where: { $0 != shown && notMade.contains($0) && !unsaved.contains($0) }) {
      make(Job(photo: photo, change: changes[photo]), always: true)
    } else if let i = queued.firstIndex(where: { !unsaved.contains($0) }) {
      make(Job(photo: queued.remove(at: i), change: nil), always: true, isQueued: true)
    }
  }

  private func load(_ photo: Int) {
    loading.insert(photo)
    let change = changes[photo]
    loadQueue.async(qos: photo == shown ? .userInitiated : .utility) { [weak self, maker] in
      let loaded = autoreleasepool { maker.load(photo: photo) }
      self?.loaded(photo, loaded, change: change)
    }
  }

  private func loaded(_ photo: Int, _ loaded: LoadedPreview, change: Int?) {
    let isReady = lock.withLock {
      loading.remove(photo)
      defer { start() }
      // of the photo as it was: again
      guard changes[photo] == change, !unsaved.contains(photo) else { return false }
      switch loaded {
      // the canvas's frame may have come meanwhile, which is the render
      case .ready(let preview): if kept[photo] == nil { keep(preview, as: photo) }
      case .notMade: notMade.insert(photo)
      case .failed: failed.insert(photo)
      }
      return kept[photo] != nil
    }
    if isReady { DispatchQueue.main.async { MainActor.assumeIsolated { self.onReady?(photo) } } }
  }

  private func make(_ job: Job, always: Bool, isQueued: Bool = false) {
    let photo = job.photo
    making = photo
    maker.stop(false)
    let change = changes[photo]
    // it shows the edit before a later one
    let frame = job.change == change ? job.frame : nil
    makeQueue.async { [weak self, maker] in
      let made = autoreleasepool { maker.make(photo: photo, frame: frame, always: always) }
      self?.lock.withLock {
        guard let self else { return }
        self.making = nil
        if made == .stopped {
          if isQueued { self.queued.insert(photo, at: 0) } else if !always { self.jobs.append(job) }
        } else {
          if isQueued { self.queuedSet.remove(photo) }
          // the canvas's frame gives way to it: it is larger, or smaller in
          // memory. not one of a later edit
          if made == .kept, self.changes[photo] == change, let old = self.kept.removeValue(forKey: photo) { self.keptBytes -= old.preview.bytes }
          self.notMade.remove(photo)
          if made == .failed, self.changes[photo] == change { self.failed.insert(photo) }
        }
        self.start()
      }
    }
  }

  private func keep(_ preview: LargePreview, as photo: Int) {
    if let old = kept[photo] { keptBytes -= old.preview.bytes }
    clock += 1
    kept[photo] = Kept(preview: preview, used: clock)
    keptBytes += preview.bytes
    guard keptBytes > memoryLimit else { return }
    // those not wanted first, then the farthest
    let ranks = Dictionary(wanted.enumerated().map { ($1, $0) }) { first, _ in first }
    let order = kept.sorted { a, b in
      let (x, y) = (ranks[a.key] ?? .max, ranks[b.key] ?? .max)
      return x == y ? a.value.used < b.value.used : x > y
    }
    for (old, k) in order where old != shown && old != wanted.first {
      guard keptBytes > memoryLimit else { return }
      kept[old] = nil
      keptBytes -= k.preview.bytes
      // else it would be loaded again at once, to push out another
      if ranks[old] != nil { wanted.removeAll { $0 == old } }
    }
  }

  // MARK: for tests

  var memoryBytes: Int { lock.withLock { keptBytes } }
  /// nothing runs, or could be started
  public var isIdle: Bool {
    lock.withLock {
      making == nil && loading.isEmpty
        && (canvasBusy || (isQuiet && !othersWork && jobs.isEmpty && queued.isEmpty && !wanted.contains { $0 != shown && notMade.contains($0) }))
    }
  }
}

/// of the library's photos
final class LibraryPreviews: LargePreviewMaker {
  private let store: ThumbnailStore
  private let codec: PreviewCodec
  private let stopped = Mutex(false)

  init(store: ThumbnailStore, codec: PreviewCodec) { (self.store, self.codec) = (store, codec) }

  func load(photo: Int) -> LoadedPreview {
    guard let look = PhotoLook(photo: photo) else { return .failed }
    let file = look.file
    if let url = store.url(photo: photo, size: LargePreview.side, look: look.name, file: file) {
      if let data = try? Data(contentsOf: url), let texture = codec.decode(data, side: LargePreview.side) {
        return .ready(LargePreview(texture: texture, isRender: true))
      }
      store.drop(url, photo: photo)
    }
    guard file != nil else { return .failed }
    // some cameras leave a tiny one
    guard !look.isRendered, let data = look.embedded,
          let texture = codec.decode(data, side: LargePreview.side, turned: look.orientation),
          look.isJPEG || max(texture.width, texture.height) * 3 >= LargePreview.side else { return .notMade }
    return .ready(LargePreview(texture: texture, isRender: false))
  }

  func make(photo: Int, frame: MTLTexture?, always: Bool) -> MadePreview {
    guard let look = PhotoLook(photo: photo), let file = look.file else { return .failed }
    guard always || look.isRendered,
          store.url(photo: photo, size: LargePreview.side, look: look.name, file: file) == nil else { return .notNeeded }
    guard let data = frame.map({ codec.encode($0) }) ?? render(photo) else { return stopped.withLock { $0 } ? .stopped : .failed }
    // an edit saved meanwhile may be in it, or not
    if PhotoLook(photo: photo)?.name == look.name {
      store.save(data, photo: photo, size: LargePreview.side, look: look.name, file: file)
      // the disk is full: it would be made over and over
      if store.url(photo: photo, size: LargePreview.side, look: look.name, file: file) == nil { return .failed }
    }
    return .kept
  }

  private func render(_ photo: Int) -> Data? {
    var width: Int32 = 0, height: Int32 = 0
    guard let pixels = dte_photo_render_large(Int32(photo), Int32(LargePreview.side), &width, &height) else { return nil }
    let data = Data(bytesNoCopy: pixels, count: Int(width) * Int(height) * 16, deallocator: .custom { p, _ in dte_free(p) })
    return codec.encode(pixels: data, width: Int(width), height: Int(height))
  }

  func stop(_ stop: Bool) {
    stopped.withLock { $0 = stop }
    dte_preview_stop(stop ? 1 : 0)
  }
}
