import CDTEngine
import CoreGraphics
import Foundation
import ImageIO
import Metal
import Synchronization
import Testing
@testable import DarktableKit

private let device = MTLCreateSystemDefaultDevice()!

private func texture(_ side: Int = 16, _ format: MTLPixelFormat = .rgba16Float) -> MTLTexture {
  let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: side, height: side, mipmapped: false)
  d.storageMode = .shared
  return device.makeTexture(descriptor: d)!
}

/// notes what it was asked for. a make waits to be let go on, or stopped
private final class FakeMaker: LargePreviewMaker {
  struct State {
    var loads: [Int] = [], makes: [Int] = [], framed: [Int] = []
    var edited: Set<Int> = [], made: Set<Int> = [], broken: Set<Int> = [], unmakable: Set<Int> = []
    var holds = false, holdsLoads = false, stopped = false, onMain = false
  }
  let state = Mutex(State())

  private func wait(while holds: (State) -> Bool) {
    while state.withLock({ holds($0) }) { usleep(1000) }
  }
  func load(photo: Int) -> LoadedPreview {
    state.withLock {
      $0.loads.append(photo)
      $0.onMain = $0.onMain || Thread.isMainThread
    }
    wait { $0.holdsLoads }
    return state.withLock { s in
      if s.broken.contains(photo) { return .failed }
      if s.made.contains(photo) { return .ready(LargePreview(texture: texture(), isRender: true)) }
      return s.edited.contains(photo) ? .notMade : .ready(LargePreview(texture: texture(), isRender: false))
    }
  }
  func make(photo: Int, frame: MTLTexture?, always: Bool) -> MadePreview {
    guard state.withLock({ s in
      guard !s.made.contains(photo), always || s.edited.contains(photo) else { return false }
      s.makes.append(photo)
      if frame != nil { s.framed.append(photo) }
      return true
    }) else { return .notNeeded }
    wait { $0.holds && !$0.stopped }
    return state.withLock { s in
      if s.stopped { return .stopped }
      if s.unmakable.remove(photo) != nil { return .failed }
      s.made.insert(photo)
      return .kept
    }
  }
  func stop(_ stop: Bool) { state.withLock { $0.stopped = stop } }
  func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
  var loads: [Int] { state.withLock { $0.loads } }
  var makes: [Int] { state.withLock { $0.makes } }
}

@MainActor
struct LargePreviewQueueTests {
  private let maker = FakeMaker()
  private func previews(memoryLimit: Int = 384 << 20, quiet: Duration = .milliseconds(20)) -> LargePreviews {
    LargePreviews(maker: maker, memoryLimit: memoryLimit, workers: 1, quiet: quiet)
  }
  private func until(_ what: @MainActor () -> Bool) async {
    for _ in 0..<3000 where !what() { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(what())
  }

  @Test func thePhotoShownThenItsNeighborsAreLoaded() async {
    let p = previews()
    var ready: [Int] = []
    p.onReady = { ready.append($0) }
    p.want(5, near: [6, 4])
    await until { ready == [5, 6, 4] }
    #expect(maker.loads == [5, 6, 4] && p.preview(of: 4) != nil && !maker.state.withLock { $0.onMain })
  }

  // an edit made since the photo was opened is not in what the disk has
  @Test func noPreviewOlderThanTheEditIsShown() async {
    let p = previews()
    p.want(1, near: [])
    await until { p.preview(of: 1) != nil }
    p.left(1, showing: nil, edited: true)
    #expect(p.preview(of: 1) == nil)
    p.want(2, near: [1])
    await until { p.preview(of: 2) != nil && p.isIdle }
    #expect(p.preview(of: 1) == nil && maker.loads == [1, 2] && p.isUnsaved(1))
    maker.set { $0.edited = [1] }
    p.saved(1, frame: nil)
    await until { p.preview(of: 1)?.isRender == true }
    #expect(maker.makes == [1] && !p.isUnsaved(1))
  }

  @Test func aLoadThatBeganBeforeTheEditIsNotShown() async {
    let p = previews()
    maker.set { $0.holdsLoads = true }
    p.want(1, near: [])
    await until { maker.loads == [1] }
    p.left(1, showing: nil, edited: true)
    maker.set { $0.holdsLoads = false }
    await until { p.isIdle }
    #expect(p.preview(of: 1) == nil)
  }

  @Test func theCanvasFrameStandsForAPhotoLeft() async {
    let p = previews()
    maker.set { $0.edited = [1] }
    let frame = texture(32)
    p.left(1, showing: LargePreview(texture: frame, isRender: true), edited: true)
    #expect(p.preview(of: 1)?.texture === frame)
    p.saved(1, frame: frame)
    await until { p.isIdle }
    #expect(maker.state.withLock { $0.framed } == [1])
    // of an edit since: not from the old frame
    maker.set { $0.made = [] }
    p.isCanvasBusy = true
    p.saved(1, frame: frame)
    p.changed(1)
    p.isCanvasBusy = false
    await until { maker.makes == [1, 1] }
    #expect(maker.state.withLock { $0.framed } == [1])
  }

  @Test func theCanvasGoesFirst() async {
    let p = previews()
    maker.set { $0.edited = [1, 2]; $0.holds = true }
    p.saved(1, frame: nil)
    await until { maker.makes == [1] }
    p.isCanvasBusy = true
    await until { p.isIdle }
    #expect(maker.state.withLock { $0.made.isEmpty })
    maker.set { $0.holds = false }
    p.saved(2, frame: nil)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(maker.makes == [1])
    p.isCanvasBusy = false
    await until { maker.state.withLock { $0.made } == [1, 2] }
  }

  @Test func aMomentsRestOfTheCanvasStartsNothing() async {
    let p = previews(quiet: .seconds(60))
    maker.set { $0.edited = [1] }
    p.isCanvasBusy = true
    p.saved(1, frame: nil)
    p.isCanvasBusy = false
    try? await Task.sleep(for: .milliseconds(100))
    #expect(maker.makes == [])
  }

  @Test func newPhotosComeAfterEverythingElse() async {
    let p = previews()
    maker.set { $0.edited = [1, 2] }
    p.areThumbnailsWorking = true
    p.make([10, 11, 10])
    p.saved(1, frame: nil)
    p.want(3, near: [2])
    await until { maker.loads == [3, 2] }
    #expect(maker.makes == [] && p.remaining == 2)
    p.areThumbnailsWorking = false
    await until { p.isIdle }
    #expect(maker.makes == [1, 2, 10, 11] && p.remaining == 0)
  }

  @Test func memoryStaysWithinItsLimit() async {
    let one = texture().allocatedSize
    let p = previews(memoryLimit: 3 * one)
    for i in 0..<6 {
      p.want(i, near: [i + 1, i + 2, i + 3, i + 4])
      await until { p.isIdle && p.preview(of: i) != nil }
      #expect(p.memoryBytes <= 3 * one && p.preview(of: i + 1) != nil)
    }
  }

  @Test func aPhotoThatCannotBeReadIsNotTriedAgain() async {
    let p = previews()
    maker.set { $0.broken = [1] }
    p.want(1, near: [])
    await until { p.isIdle }
    p.want(1, near: [])
    await until { p.isIdle }
    #expect(maker.loads == [1] && p.preview(of: 1) == nil)
  }

  @Test func onceItsDiskIsBackItIsTriedAgain() async {
    let p = previews()
    maker.set { $0.broken = [1] }
    p.want(1, near: [])
    await until { p.isIdle }
    maker.set { $0.broken = [] }
    p.retryFailed()
    await until { p.preview(of: 1) != nil }
    #expect(maker.loads == [1, 1])
  }

  @Test func aRenderOfAnOlderEditThatFailsSaysNothingOfTheNewOne() async {
    let p = previews()
    maker.set { $0.edited = [1]; $0.unmakable = [1]; $0.holds = true }
    p.want(2, near: [1])
    await until { maker.makes == [1] }
    p.changed(1)
    maker.set { $0.holds = false }
    await until { p.preview(of: 1) != nil }
    #expect(maker.makes == [1, 1])
  }
}

/// what they are written and read as
@Suite(.serialized) @MainActor
struct LargePreviewTests {
  let codec = PreviewCodec(device: device)!
  let directory = Fixture.scratch.appending(path: "previews-\(UUID())")

  /// linear values, four a pixel
  func read(_ t: MTLTexture) -> [Float] {
    let shared = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: t.pixelFormat, width: t.width, height: t.height, mipmapped: false)
    shared.storageMode = .shared
    let to = device.makeTexture(descriptor: shared)!
    let cmd = device.makeCommandQueue()!.makeCommandBuffer()!, blit = cmd.makeBlitCommandEncoder()!
    blit.copy(from: t, sourceSlice: 0, sourceLevel: 0, to: to, destinationSlice: 0, destinationLevel: 0, sliceCount: 1, levelCount: 1)
    blit.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()
    var v = [Float16](repeating: 0, count: t.width * t.height * 4)
    to.getBytes(&v, bytesPerRow: t.width * 8, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
    return v.map { Float($0) }
  }
  func encoded(_ v: Float) -> Float { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
  func linear(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }

  // eight bits have 103 levels from 0.3 to 0.7, and show them as bands
  @Test func aSmoothSkyKeepsTenBits() throws {
    let w = 3000, h = 64
    var px = [Float](repeating: 0, count: w * h * 4)
    for y in 0..<h { for x in 0..<w { for c in 0..<3 { px[(y * w + x) * 4 + c] = linear(0.3 + 0.4 * Float(x) / Float(w - 1)) } } }
    let file = try #require(codec.encode(pixels: px.withUnsafeBytes { Data($0) }, width: w, height: h))
    let source = try #require(CGImageSourceCreateWithData(file as CFData, nil))
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect(properties[kCGImagePropertyDepth] as? Int == 10 && properties[kCGImagePropertyProfileName] as? String == "Display P3")
    let texture = try #require(codec.decode(file, side: w)), back = read(texture)
    let row = (0..<w).map { encoded(back[(h / 2 * w + $0) * 4 + 1]) }
    #expect(Set(row.map { Int(($0 * 4096).rounded()) }).count > 380)
    #expect(row.enumerated().allSatisfy { abs($0.element - (0.3 + 0.4 * Float($0.offset) / Float(w - 1))) < 0.003 })
  }

  /// red, green over blue, white, in quarters
  func quarters(_ w: Int, _ h: Int) -> [Float] {
    (0..<w * h).flatMap { i -> [Float] in
      switch (i % w < w / 2, i / w < h / 2) {
      case (true, true): [0.8, 0.05, 0.05, 0]
      case (false, true): [0.05, 0.6, 0.05, 0]
      case (true, false): [0.05, 0.05, 0.8, 0]
      case (false, false): [0.8, 0.8, 0.8, 0]
      }
    }
  }
  func colors(_ t: MTLTexture) -> [Int] {
    let v = read(t)
    return [(1, 1), (3, 1), (1, 3), (3, 3)].map { x, y in
      let i = (t.height * y / 4 * t.width + t.width * x / 4) * 4
      return v[i] > 0.4 && v[i + 1] > 0.4 ? 3 : (0..<3).max { v[i + $0] < v[i + $1] }!
    }
  }

  @Test func aFrameOfTheCanvasIsNotTurned() throws {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 300, height: 200, mipmapped: false)
    d.storageMode = .shared
    let frame = device.makeTexture(descriptor: d)!
    frame.replace(region: MTLRegionMake2D(0, 0, 300, 200), mipmapLevel: 0, withBytes: quarters(300, 200), bytesPerRow: 300 * 16)
    let file = try #require(codec.encode(frame)), back = try #require(codec.decode(file, side: 3000))
    #expect(back.width == 300 && back.height == 200 && colors(back) == [0, 1, 2, 3])
    #expect(zip(read(back)[..<3], quarters(300, 200)[..<3]).allSatisfy { abs($0 - $1) < 0.03 })
  }

  // against the thumbnails', which are held against the canvas
  @Test func thePictureInAFileIsTurnedAsItsThumbnail() throws {
    let file = try #require(quarters(320, 200).withUnsafeBytes { codec.encode(pixels: Data($0), width: 320, height: 200) })
    let image = try #require(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(file as CFData, nil)!, 0, nil))
    for turn in Orientation.all {
      let large = try #require(codec.decode(file, side: 160, turned: turn)), small = try #require(image.drawn(turn))
      #expect(max(large.width, large.height) == 160 && (large.width < large.height) == (small.width < small.height))
      let data = small.dataProvider!.data! as Data
      let want = [(1, 1), (3, 1), (1, 3), (3, 3)].map { x, y -> Int in
        let i = small.height * y / 4 * small.bytesPerRow + small.width * x / 4 * 4
        // BGRA
        let v = [data[i + 2], data[i + 1], data[i]]
        return v.allSatisfy { $0 > 170 } ? 3 : (0..<3).max { v[$0] < v[$1] }!
      }
      #expect(colors(large) == want, "\(turn)")
    }
  }

  @Test func anEditedPhotoIsKeptAndReadBackAsItsEdit() async throws {
    let store = ThumbnailStore(directory: directory, limit: 1 << 30, type: "heic")
    let maker = LibraryPreviews(store: store, codec: codec)
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    let id = s.libraryID
    func off<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T { await Task.detached { work() }.value }
    func mean(_ l: LoadedPreview) throws -> Float {
      guard case .ready(let p) = l, p.isRender else { throw CocoaError(.featureUnsupported) }
      let v = read(p.texture)
      return stride(from: 1, to: v.count, by: 4).reduce(Float(0)) { $0 + v[$1] } / Float(v.count / 4)
    }
    // without an edit it is not made, unless asked for
    #expect(s.save())
    #expect(await off { maker.make(photo: id, frame: nil, always: false) } == .notNeeded)
    #expect(s.set(op: "exposure", field: "exposure", value: 1) && s.save())
    guard case .notMade = await off({ maker.load(photo: id) }) else { throw CocoaError(.featureUnsupported) }
    #expect(await off { maker.make(photo: id, frame: nil, always: false) } == .kept)
    #expect(await off { maker.make(photo: id, frame: nil, always: true) } == .notNeeded)
    let dark = try mean(await off { maker.load(photo: id) })
    #expect(s.set(op: "exposure", field: "exposure", value: 2) && s.save())
    guard case .notMade = await off({ maker.load(photo: id) }) else { throw CocoaError(.featureUnsupported) }
    // stopped before it began
    maker.stop(true)
    #expect(await off { maker.make(photo: id, frame: nil, always: false) } == .stopped)
    maker.stop(false)
    #expect(await off { maker.make(photo: id, frame: nil, always: false) } == .kept)
    #expect(try mean(await off { maker.load(photo: id) }) > dark * 1.3)
  }
}
