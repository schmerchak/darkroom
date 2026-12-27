import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import DarktableKit

/// a maker that notes what it was asked for, and waits to be let go on
private final class FakeMaker: ThumbnailMaker {
  struct State {
    var quick: [Int] = [], renders: [Int] = []
    var running = 0, most = 0, onMain = false
    var edited: Set<Int> = [], broken: Set<Int> = []
    var holds = false
  }
  let state = Mutex(State())
  let gate = DispatchSemaphore(value: 0)

  static func image(_ side: Int = 16) -> CGImage {
    CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
  }

  private func run(_ note: (inout State) -> Void) {
    let waits = state.withLock { s in
      note(&s)
      s.running += 1
      s.most = max(s.most, s.running)
      s.onMain = s.onMain || Thread.isMainThread
      return s.holds
    }
    if waits { gate.wait() }
    state.withLock { $0.running -= 1 }
  }
  func quick(photo: Int, size: Int) -> Thumbnail? {
    run { $0.quick.append(photo) }
    return state.withLock { s in
      s.broken.contains(photo) ? Thumbnail(image: nil, state: .offline) : s.edited.contains(photo) ? nil : Thumbnail(image: Self.image())
    }
  }
  func render(photo: Int, size: Int) -> Thumbnail {
    run { $0.renders.append(photo) }
    return Thumbnail(image: Self.image(32))
  }
  func hold() { state.withLock { $0.holds = true } }
  /// lets `count` go
  func pass(_ count: Int = 1) { for _ in 0..<count { gate.signal() } }
  func letGo() { state.withLock { $0.holds = false }; pass(1000) }
  var quicks: [Int] { state.withLock { $0.quick } }
  var renders: [Int] { state.withLock { $0.renders } }
}

@MainActor
struct ThumbnailQueueTests {
  private let maker = FakeMaker()
  /// of one of its thumbnails: a surface's rows may be longer than the image's
  private static let bytes = Thumbnail(image: FakeMaker.image()).image.map { $0.bytesPerRow * $0.height }!

  @Test func inSightFirstThenNearInOrder() async {
    let q = ThumbnailQueue(maker: maker, workers: 1)
    maker.hold()
    q.want("filmstrip", visible: [1], pixels: 200)
    q.want("grid", visible: [5, 6, 7], near: [4, 8], pixels: 200)
    maker.letGo()
    await until { q.isIdle }
    #expect(maker.quicks == [1, 5, 6, 7, 4, 8])
    #expect(!maker.state.withLock { $0.onMain })
  }

  // scrolled on: of thousands passed by, only those that had started are made
  @Test func whatIsNoLongerWantedIsDropped() async {
    let q = ThumbnailQueue(maker: maker, workers: 2)
    maker.hold()
    for top in stride(from: 0, to: 5000, by: 20) {
      q.want("grid", visible: Array(top..<top + 20), near: Array(top + 20..<top + 40), pixels: 200)
    }
    q.want("grid", visible: [9001, 9002], pixels: 200)
    maker.letGo()
    await until { q.isIdle }
    #expect(Set(maker.quicks) == [0, 1, 9001, 9002] && maker.quicks.count == 4)
    // a view that is gone wants nothing
    maker.hold()
    q.want("grid", visible: [1, 2, 3, 4, 5], pixels: 200)
    q.want("grid", visible: [], pixels: 200)
    maker.letGo()
    await until { q.isIdle }
    #expect(!maker.quicks.contains(5))
  }

  @Test func eachIsMadeOnce() async {
    let q = ThumbnailQueue(maker: maker)
    var ready: [Int] = []
    q.onReady = { ready.append($0) }
    maker.hold()
    for _ in 0..<5 {
      q.want("grid", visible: [1, 2], pixels: 200)
      q.want("filmstrip", visible: [2, 1], pixels: 256)
    }
    #expect(q.thumbnail(of: 1, pixels: 200) == nil)
    maker.letGo()
    await until { ready.count == 2 }
    q.want("grid", visible: [1, 2], pixels: 200)
    await until { q.isIdle }
    #expect(maker.quicks.sorted() == [1, 2] && ready.sorted() == [1, 2])
    #expect(q.thumbnail(of: 1, pixels: 200)?.image != nil)
  }

  @Test func aStaleOneIsNotGivenAsCurrent() async {
    let q = ThumbnailQueue(maker: maker)
    q.want("grid", visible: [1], pixels: 200)
    await until { q.thumbnail(of: 1, pixels: 200, current: true) != nil }
    maker.state.withLock { $0.edited = [1] }
    q.isCanvasBusy = true
    q.changed(1)
    #expect(q.thumbnail(of: 1, pixels: 200) != nil && q.thumbnail(of: 1, pixels: 200, current: true) == nil)
    q.isCanvasBusy = false
    await until { q.thumbnail(of: 1, pixels: 200, current: true) != nil }
  }

  @Test func neverMoreThanItsWorkers() async {
    let q = ThumbnailQueue(maker: maker, workers: 3)
    maker.hold()
    q.want("grid", visible: Array(0..<50), pixels: 200)
    await until { maker.quicks.count == 3 }
    maker.letGo()
    await until { q.isIdle }
    #expect(maker.quicks.count == 50 && maker.state.withLock { $0.most } <= 3)
  }

  // the camera's previews do not wait for a render, nor renders for a busy canvas
  @Test func rendersOneAtATimeAndNotBesideTheCanvas() async {
    let q = ThumbnailQueue(maker: maker, workers: 2)
    maker.state.withLock { $0.edited = [1, 3, 5] }
    q.isCanvasBusy = true
    q.want("grid", visible: [1, 2, 3, 4, 5], pixels: 200)
    await until { q.isIdle }
    #expect(maker.quicks.count == 5 && maker.renders.isEmpty)
    #expect(q.thumbnail(of: 4, pixels: 200) != nil && q.thumbnail(of: 1, pixels: 200) == nil)
    maker.hold()
    q.isCanvasBusy = false
    await until { maker.renders == [1] }
    // busy again while one runs: that one ends, the next waits
    q.isCanvasBusy = true
    maker.letGo()
    await until { q.thumbnail(of: 1, pixels: 200) != nil }
    #expect(maker.renders == [1])
    // out of sight by the time there is time: not rendered
    q.want("grid", visible: [5, 4], pixels: 200)
    q.isCanvasBusy = false
    await until { q.thumbnail(of: 5, pixels: 200) != nil }
    await until { q.isIdle }
    #expect(maker.renders == [1, 5] && maker.quicks.count == 5)
  }

  @Test func madeAgainAfterAnEdit() async {
    let q = ThumbnailQueue(maker: maker)
    q.want("grid", visible: [1, 2], pixels: 200)
    await until { q.isIdle }
    maker.state.withLock { $0.edited = [1] }
    maker.hold()
    q.changed(1)
    // the old one is shown until the new one is there
    #expect(q.thumbnail(of: 1, pixels: 200)?.image?.width == 16)
    maker.letGo()
    await until { q.thumbnail(of: 1, pixels: 200)?.image?.width == 32 }
    await until { q.isIdle }
    #expect(maker.quicks.sorted() == [1, 1, 2])
    // one that nobody shows is made when it is wanted again
    q.want("grid", visible: [3], pixels: 200)
    await until { q.isIdle }
    q.changed(1)
    await until { q.isIdle }
    #expect(maker.renders == [1])
    q.want("grid", visible: [1], pixels: 200)
    await until { maker.renders == [1, 1] }
  }

  // changed while it is being made: what was made is of the photo before
  @Test func changedWhileItIsMade() async {
    let q = ThumbnailQueue(maker: maker, workers: 1)
    var ready = 0
    q.onReady = { _ in ready += 1 }
    maker.hold()
    q.want("grid", visible: [1], pixels: 200)
    await until { maker.quicks == [1] }
    q.changed(1)
    maker.pass()
    await until { maker.quicks == [1, 1] }
    #expect(q.thumbnail(of: 1, pixels: 200) == nil && ready == 0)
    maker.letGo()
    await until { ready == 1 }
  }

  @Test func aFailureIsNotTriedOverAndOver() async {
    let q = ThumbnailQueue(maker: maker)
    maker.state.withLock { $0.broken = [1] }
    for _ in 0..<3 {
      q.want("grid", visible: [1, 2], pixels: 200)
      await until { q.isIdle }
    }
    #expect(q.thumbnail(of: 1, pixels: 200)?.state == .offline && maker.quicks.count == 2)
    // the disk is connected
    maker.state.withLock { $0.broken = [] }
    q.retryFailed()
    await until { q.thumbnail(of: 1, pixels: 200)?.state == .ready }
    #expect(maker.quicks.count == 3)
  }

  // a folder of thousands scrolled through: memory stays within its limit, and
  // what is in sight stays
  @Test func memoryHasALimit() async {
    let one = Self.bytes
    let q = ThumbnailQueue(maker: maker, memoryLimit: 100 * one)
    for top in stride(from: 0, to: 2000, by: 50) {
      q.want("grid", visible: Array(top..<top + 50), pixels: 200)
      await until { q.isIdle }
      #expect(q.memoryBytes <= 100 * one)
      #expect((top..<top + 50).allSatisfy { q.thumbnail(of: $0, pixels: 200) != nil })
    }
    #expect(maker.quicks.count == 2000 && q.thumbnail(of: 0, pixels: 200) == nil)
  }

  // more is wanted than fits: those in sight are made first, and are not
  // dropped for those around them
  @Test func whatIsInSightStaysWhenMemoryIsShort() async {
    let one = Self.bytes
    let q = ThumbnailQueue(maker: maker, memoryLimit: 10 * one, workers: 1)
    q.want("grid", visible: Array(196..<200), near: Array(1000..<1010), pixels: 200)
    await until { q.isIdle }
    func isKept(_ photo: Int) -> Bool { q.thumbnail(of: photo, pixels: 200) != nil }
    #expect((196..<200).allSatisfy(isKept) && isKept(1000) && !isKept(1008))
    #expect(q.memoryBytes <= 10 * one)
  }

  @Test func anotherSizeUntilItsOwnIsThere() async {
    let q = ThumbnailQueue(maker: maker)
    q.want("filmstrip", visible: [1], pixels: 200)
    await until { q.isIdle }
    #expect(q.thumbnail(of: 1, pixels: 1000) != nil)
    q.want("grid", visible: [1], pixels: 1000)
    await until { q.isIdle }
    #expect(maker.quicks == [1, 1])
    #expect([1, 256, 257, 512, 1025, 9000].map(Thumbnail.size) == [256, 256, 512, 512, 2048, 2048])
  }
}

struct ThumbnailStoreTests {
  let directory = Fixture.scratch.appending(path: "thumbnails-\(UUID())")
  func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted() }

  @Test func keptForTheNextLaunch() {
    do {
      let s = ThumbnailStore(directory: directory, limit: 1 << 20)
      #expect(s.load(photo: 1, size: 256, look: "a", file: "f") == nil)
      s.save(FakeMaker.image(), photo: 1, size: 256, look: "a", file: "f")
    }
    let s = ThumbnailStore(directory: directory, limit: 1 << 20)
    #expect(s.load(photo: 1, size: 256, look: "a", file: "f")?.width == 16)
    // another edit, another file, size or photo
    #expect(s.load(photo: 1, size: 256, look: "b", file: "f") == nil && s.load(photo: 1, size: 256, look: "a", file: "g") == nil)
    #expect(s.load(photo: 1, size: 512, look: "a", file: "f") == nil && s.load(photo: 11, size: 256, look: "a", file: "f") == nil)
    // the file cannot be seen
    #expect(s.load(photo: 1, size: 256, look: "a", file: nil) != nil && s.load(photo: 1, size: 256, look: "b", file: nil) == nil)
  }

  @Test func anEditedOneTakesThePlaceOfTheLast() {
    let s = ThumbnailStore(directory: directory, limit: 1 << 20)
    for look in ["a", "b", "b"] { s.save(FakeMaker.image(), photo: 1, size: 256, look: look, file: "f") }
    s.save(FakeMaker.image(), photo: 1, size: 512, look: "a", file: "f")
    #expect(files() == ["1-256-b-f.jpg", "1-512-a-f.jpg"])
    let bytes = s.bytes
    #expect(bytes == ThumbnailStore(directory: directory, limit: 1 << 20).bytes && bytes > 0)
  }

  @Test func overItsLimitTheLongestUnusedGo() {
    let one = { () -> Int in
      let s = ThumbnailStore(directory: Fixture.scratch.appending(path: "thumbnails-\(UUID())"), limit: 1 << 20)
      s.save(FakeMaker.image(), photo: 1, size: 256, look: "a", file: "f")
      return s.bytes
    }()
    let s = ThumbnailStore(directory: directory, limit: 20 * one)
    for photo in 0..<100 {
      s.save(FakeMaker.image(), photo: photo, size: 256, look: "a", file: "f")
      #expect(s.load(photo: 0, size: 256, look: "a", file: "f") != nil)
      #expect(s.bytes <= 20 * one)
    }
    #expect(files().contains("0-256-a-f.jpg") && files().contains("99-256-a-f.jpg") && !files().contains("50-256-a-f.jpg"))
  }

  @Test func thoseOfPhotosThatLeftAreSwept() async {
    let s = ThumbnailStore(directory: directory, limit: 1 << 20)
    for photo in [1, 2] { s.save(FakeMaker.image(), photo: photo, size: 256, look: "a", file: "f") }
    s.save(FakeMaker.image(), photo: 2, size: 512, look: "a", file: "f")
    await ThumbnailStore.sweep([s]) {
      // added since
      s.save(FakeMaker.image(), photo: 3, size: 256, look: "a", file: "f")
      return [1]
    }
    #expect(files() == ["1-256-a-f.jpg", "3-256-a-f.jpg"])
    #expect(s.bytes == ThumbnailStore(directory: directory, limit: 1 << 20).bytes)
  }

  // written by a process that was killed, or emptied: made again
  @Test func aDamagedOneGoes() throws {
    let s = ThumbnailStore(directory: directory, limit: 1 << 20)
    s.save(FakeMaker.image(), photo: 1, size: 256, look: "a", file: "f")
    let file = directory.appending(path: "1-256-a-f.jpg")
    try Data(contentsOf: file).prefix(60).write(to: file)
    #expect(s.load(photo: 1, size: 256, look: "a", file: "f") == nil && files().isEmpty)
    s.save(FakeMaker.image(), photo: 1, size: 256, look: "a", file: "f")
    try FileManager.default.removeItem(at: directory)
    #expect(s.load(photo: 1, size: 256, look: "a", file: "f") == nil)
    s.save(FakeMaker.image(), photo: 1, size: 256, look: "a", file: "f")
    #expect(s.load(photo: 1, size: 256, look: "a", file: "f") != nil)
  }
}
