import CoreGraphics
import Foundation

/// the thumbnails that views want, made on workers and kept in memory. each
/// view says which photos it shows, and which come next, again at every
/// scroll: those in sight are made first, and one no longer wanted is not
/// started. nothing here waits: every call is for the main thread
///
///     queue.onReady = { photo in ... }        // draw that photo's cell again
///     queue.want("grid", visible: ids, near: idsAround, pixels: 400)
///     queue.thumbnail(of: id, pixels: 400)    // in a cell: nil until onReady
///     queue.changed(id)                       // once its edit is saved
///     queue.isCanvasBusy = true               // while the open photo renders
public final class ThumbnailQueue: @unchecked Sendable {
  struct Key: Hashable {
    let photo: Int
    let size: Int
  }
  private struct Kept {
    let thumbnail: Thumbnail
    let bytes: Int
    /// made before the photo changed: shown until the new one is there
    var isStale = false
    var used: Int
  }
  private struct Want {
    let visible: [Key]
    let near: [Key]
  }

  /// a photo's thumbnail is there, or is known not to come. on the main thread
  @MainActor public var onReady: (@MainActor (Int) -> Void)?

  /// told when there begins to be work, and when there is none left. called
  /// on any thread, with the queue locked
  public var onWorking: (@Sendable (Bool) -> Void)? {
    get { lock.withLock { tellsWorking } }
    set { lock.withLock { tellsWorking = newValue } }
  }

  private let maker: any ThumbnailMaker
  private let memoryLimit: Int
  private let workers: Int
  private let quickQueue = DispatchQueue(label: "thumbnails", qos: .utility, attributes: .concurrent)
  private let renderQueue = DispatchQueue(label: "thumbnails.render", qos: .utility)

  private let lock = NSLock()
  // the lock's
  private var wants: [String: Want] = [:]
  /// what is wanted, first to last: `inSight` of them, then those around
  private var rank: [Key: Int] = [:]
  private var inSight = 0
  /// to start, the last one first
  private var quick: [Key] = []
  private var renders: [Key] = []
  /// not to be had without rendering
  private var needsRender: Set<Key> = []
  private var running: Set<Key> = []
  private var quickRunning = 0
  private var isRendering = false
  private var canvasBusy = false
  private var tellsWorking: (@Sendable (Bool) -> Void)?
  private var working = false
  private var kept: [Key: Kept] = [:]
  private var keptBytes = 0
  private var clock = 0
  /// counts a photo's changes
  private var changes: [Int: Int] = [:]

  /// of the library's photos, kept on disk in `directory` too
  public convenience init(directory: URL, diskLimit: Int = 2 << 30, memoryLimit: Int = 256 << 20) {
    self.init(maker: LibraryThumbnails(store: ThumbnailStore(directory: directory, limit: diskLimit)),
              memoryLimit: memoryLimit)
  }

  init(maker: any ThumbnailMaker, memoryLimit: Int = 256 << 20, workers: Int = 4) {
    (self.maker, self.memoryLimit, self.workers) = (maker, memoryLimit, workers)
  }

  /// what a view shows, in place of what it wanted before: the photos in
  /// sight, then those to have ready, nearest first, no side longer than
  /// `pixels`. nothing for a view that is gone
  public func want(_ view: String, visible: [Int], near: [Int] = [], pixels: Int) {
    want(view, visible: visible.map { ($0, pixels) }, near: near.map { ($0, pixels) })
  }

  /// the same with each photo at a size of its own
  public func want(_ view: String, visible: [(photo: Int, pixels: Int)], near: [(photo: Int, pixels: Int)]) {
    func keys(_ photos: [(photo: Int, pixels: Int)]) -> [Key] {
      photos.map { Key(photo: $0.photo, size: Thumbnail.size(for: $0.pixels)) }
    }
    lock.withLock {
      wants[view] = visible.isEmpty && near.isEmpty ? nil : Want(visible: keys(visible), near: keys(near))
      sort()
      start()
    }
  }

  /// what there is of a photo now: at this size, or at another until that is
  /// made. `current`: none from before the photo changed
  public func thumbnail(of photo: Int, pixels: Int, current: Bool = false) -> Thumbnail? {
    let size = Thumbnail.size(for: pixels)
    return lock.withLock {
      let others = Thumbnail.sizes.filter { $0 > size } + Thumbnail.sizes.filter { $0 < size }.reversed()
      for s in [size] + others {
        let key = Key(photo: photo, size: s)
        guard let k = kept[key], !current || !k.isStale else { continue }
        clock += 1
        kept[key]!.used = clock
        return k.thumbnail
      }
      return nil
    }
  }

  /// a photo's edit was saved, or its file is another: its thumbnails are
  /// made again
  public func changed(_ photo: Int) {
    lock.withLock {
      changes[photo, default: 0] += 1
      for size in Thumbnail.sizes {
        kept[Key(photo: photo, size: size)]?.isStale = true
        needsRender.remove(Key(photo: photo, size: size))
      }
      sort()
      start()
    }
  }

  /// photos were added to the library: what there is of them shows until they
  /// have thumbnails by their ids there
  public func admitted(_ photos: [Int: PhotoAdmission.Admitted]) {
    lock.withLock {
      for (photo, now) in photos {
        for size in Thumbnail.sizes {
          guard var k = kept.removeValue(forKey: Key(photo: photo, size: size)) else { continue }
          let key = Key(photo: now.photo, size: size)
          guard kept[key] == nil else {
            keptBytes -= k.bytes
            continue
          }
          k.isStale = true
          kept[key] = k
        }
      }
    }
  }

  /// a disk was connected, or taken off: photos that had no file, or could
  /// not be read, are tried again
  public func retryFailed() {
    lock.withLock {
      for (key, k) in kept where k.thumbnail.state != .ready { kept[key]!.isStale = true }
      sort()
      start()
    }
  }

  /// nothing is rendered while it is: a thumbnail's render shares the GPU
  /// with the open photo's, and cannot be stopped once it runs
  public var isCanvasBusy: Bool {
    get { lock.withLock { canvasBusy } }
    set {
      lock.withLock {
        canvasBusy = newValue
        start()
      }
    }
  }

  // MARK: with the lock held

  private func isOpen(_ key: Key) -> Bool { !running.contains(key) && kept[key]?.isStale != false }

  private func sort() {
    rank.removeAll(keepingCapacity: true)
    let views = wants.sorted { $0.key < $1.key }.map(\.value)
    func add(_ keys: [Key]) {
      for key in keys where rank[key] == nil {
        rank[key] = rank.count
        kept[key]?.used = clock + 1
      }
    }
    add(views.flatMap(\.visible))
    inSight = rank.count
    add(views.flatMap(\.near))
    clock += 1
    needsRender = needsRender.filter { rank[$0] != nil }
    let open = rank.filter { isOpen($0.key) }.sorted { $0.value > $1.value }.map(\.key)
    quick = open.filter { !needsRender.contains($0) }
    renders = open.filter(needsRender.contains)
  }

  private func start() {
    while quickRunning < workers, let key = quick.popLast() {
      quickRunning += 1
      run(key, on: quickQueue) { [maker] in maker.quick(photo: key.photo, size: key.size) }
    }
    if !isRendering, !canvasBusy, let key = renders.popLast() {
      isRendering = true
      run(key, on: renderQueue) { [maker] in maker.render(photo: key.photo, size: key.size) }
    }
    let works = quickRunning > 0 || isRendering || !renders.isEmpty
    if works != working {
      working = works
      tellsWorking?(works)
    }
  }

  private func run(_ key: Key, on queue: DispatchQueue, _ make: @escaping @Sendable () -> Thumbnail?) {
    running.insert(key)
    let change = changes[key.photo]
    queue.async { [weak self] in
      let made = autoreleasepool(invoking: make)
      self?.finished(key, made, isQuick: queue !== self?.renderQueue, change: change)
    }
  }

  private func finished(_ key: Key, _ made: Thumbnail?, isQuick: Bool, change: Int?) {
    let isReady = lock.withLock {
      running.remove(key)
      if isQuick { quickRunning -= 1 } else { isRendering = false }
      defer { start() }
      // of the photo as it was: again
      guard changes[key.photo] == change else {
        sort()
        return false
      }
      guard let made else {
        if let r = rank[key] {
          needsRender.insert(key)
          renders.insert(key, at: renders.firstIndex { rank[$0]! < r } ?? renders.endIndex)
        }
        return false
      }
      keep(made, as: key)
      return true
    }
    if isReady { DispatchQueue.main.async { MainActor.assumeIsolated { self.onReady?(key.photo) } } }
  }

  private func keep(_ thumbnail: Thumbnail, as key: Key) {
    clock += 1
    let bytes = thumbnail.image.map { $0.bytesPerRow * $0.height } ?? 0
    keptBytes += bytes - (kept[key]?.bytes ?? 0)
    kept[key] = Kept(thumbnail: thumbnail, bytes: bytes, used: clock)
    needsRender.remove(key)
    guard keptBytes > memoryLimit else { return }
    // those not wanted first, then the farthest. those in sight stay: their
    // cells would be empty until the next scroll
    let order = kept.compactMap { old, k -> (key: Key, bytes: Int, order: Int)? in
      let r = rank[old]
      guard k.bytes > 0, r.map({ $0 >= inSight }) ?? true else { return nil }
      return (old, k.bytes, r.map { Int.max - $0 } ?? k.used)
    }.sorted { $0.order < $1.order }
    for old in order {
      guard keptBytes > memoryLimit / 10 * 9 else { return }
      kept[old.key] = nil
      keptBytes -= old.bytes
    }
  }

  // MARK: for tests

  var memoryBytes: Int { lock.withLock { keptBytes } }
  /// nothing runs, or could be started
  var isIdle: Bool { lock.withLock { running.isEmpty && quick.isEmpty && (renders.isEmpty || canvasBusy) } }
}
