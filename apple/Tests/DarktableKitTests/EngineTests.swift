import CDTEngine
import Foundation
import Testing
@testable import DarktableKit

/// darktable can be started once per process, so every test shares one engine
enum Fixture {
  static let repo = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  static let scratch: URL = {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "dtengine-tests-\(ProcessInfo.processInfo.processIdentifier)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }()

  // a fresh copy on each use: darktable writes an XMP sidecar next to
  // what it imports, and suites run in parallel. sessions on one file share
  // its history in the library, so one test's saved edits leaked into
  // another's starting state
  static var raw: String {
    let copy = scratch.appending(path: "mire1-\(UUID().uuidString).cr2")
    try! FileManager.default.copyItem(
      at: repo.appending(path: "src/tests/integration/images/mire1.cr2"), to: copy)
    return copy.path
  }

  // dt_init must run on the main thread; the tests then render on the
  // GPU as the app does
  @MainActor static let engine: Engine = {
    let config = scratch.appending(path: "config")
    try! FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    let engine = try! Engine(root: repo.appending(path: "build").path,
                             configDirectory: config.path,
                             library: ":memory:")
    openCL = engine.startOpenCL()
    return engine
  }()
  nonisolated(unsafe) static var openCL = false
}

/// mean of the RGB channels, a rough brightness
func meanLevel(_ frame: Frame) -> Double {
  let px = frame.pixels
  var sum = 0.0
  for i in stride(from: 0, to: px.count, by: 4) {
    sum += Double(px[i] + px[i + 1] + px[i + 2])
  }
  return sum / Double(px.count / 4 * 3)
}

@Suite(.serialized) @MainActor
struct EngineTests {
  @Test func opensAndRendersIntoViewport() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    let frame = try #require(session.render())
    #expect(frame.width > 0 && frame.width <= 800)
    #expect(frame.height > 0 && frame.height <= 600)
    // fit: one side fills the viewport
    #expect(frame.width >= 798 || frame.height >= 598)
    #expect(frame.pixels.count == frame.width * frame.height * 4)
    #expect(meanLevel(frame) > 0.01)
  }

  @Test func openingAMissingFileFails() {
    #expect(Fixture.engine.open(path: "/nonexistent.cr2") == nil)
  }

  // darktable imports any file with a raw's extension; only decoding it
  // shows it is not an image
  @Test func openingAFileThatIsNotAnImageFails() throws {
    let bad = Fixture.scratch.appending(path: "not-an-image-\(UUID().uuidString).cr2")
    try Data("not a raw".utf8).write(to: bad)
    #expect(Fixture.engine.open(path: bad.path) == nil)
  }

  @Test func queuedValueIsReadBackAndClamped() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let before = session.generation
    #expect(session.set(op: "exposure", field: "exposure", value: 1.25))
    #expect(session.generation > before)
    #expect(session.get(op: "exposure", field: "exposure") == 1.25)
    #expect(session.set(op: "exposure", field: "exposure", value: 100))
    #expect(session.get(op: "exposure", field: "exposure") == 18)
  }

  @Test func aBatchOfChangesRendersWhole() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 400, height: 300)
    let start = try #require(session.get(op: "exposure", field: "exposure"))
    let base = try #require(session.render())
    try session.batch {
      session.set(op: "exposure", field: "exposure", value: start + 1)
      // a pass that starts inside the batch renders without any of it
      let mid = try #require(session.render())
      #expect(mid.generation == base.generation)
      #expect(abs(meanLevel(mid) - meanLevel(base)) < 1e-4)
    }
    let after = try #require(session.render())
    #expect(after.generation == session.generation)
    #expect(meanLevel(after) > meanLevel(base) * 1.1)
  }

  @Test func raisingExposureBrightensTheRender() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    let start = try #require(session.get(op: "exposure", field: "exposure"))
    let base = try #require(session.render())

    session.set(op: "exposure", field: "exposure", value: start + 1)
    let brighter = try #require(session.render())
    #expect(brighter.generation == session.generation)
    #expect(meanLevel(brighter) > meanLevel(base) * 1.1)
  }

  @Test func cachedEditMatchesAFreshRender() throws {
    let edited = try #require(Fixture.engine.open(path: Fixture.raw))
    edited.setViewport(width: 800, height: 600)
    let start = try #require(edited.get(op: "exposure", field: "exposure"))
    _ = edited.render()
    // two edits: the first pass stores exposure's input in the cache, the
    // second renders from it
    edited.set(op: "exposure", field: "exposure", value: start + 0.3)
    _ = edited.render()
    edited.set(op: "exposure", field: "exposure", value: start + 0.6)
    let cached = try #require(edited.render())

    let fresh = try #require(Fixture.engine.open(path: Fixture.raw))
    fresh.setViewport(width: 800, height: 600)
    fresh.set(op: "exposure", field: "exposure", value: start + 0.6)
    let direct = try #require(fresh.render())

    #expect(cached.width == direct.width && cached.height == direct.height)
    var worst: Float = 0
    for i in 0..<min(cached.pixels.count, direct.pixels.count) {
      worst = max(worst, abs(cached.pixels[i] - direct.pixels[i]))
    }
    #expect(worst < 1e-3, "largest difference \(worst)")
  }

  @Test func editRenderIsFasterThanFirstRender() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 1600, height: 1200)
    let clock = ContinuousClock()
    let first = clock.measure { _ = session.render() }
    var edits: [Duration] = []
    for i in 1...5 {
      session.set(op: "exposure", field: "exposure", value: Double(i) * 0.1)
      edits.append(clock.measure { _ = session.render() })
    }
    let median = edits.sorted()[edits.count / 2]
    print("[timing] first render \(first), median exposure edit \(median), all \(edits)")
    // an edit reruns only the modules from exposure on, on the GPU too:
    // there the pipe keeps the edited module's input in its host cache
    // only when told it is the one being edited (important_input in
    // src/develop/pixelpipe_hb.c). without that it reruns demosaic and
    // costs about three quarters of a first render
    #expect(median < first * 0.4)
  }
}

@Suite(.serialized) @MainActor
struct AsyncEngineTests {
  @Test func openCLStartsUnlessDisabled() {
    _ = Fixture.engine
    let disabled = ProcessInfo.processInfo.environment["DTENGINE_OPENCL"] == "0"
    #expect(Fixture.openCL == !disabled)
  }

  @Test func startingOpenCLAgainConcurrentlyIsSafe() async {
    let engine = Fixture.engine
    let inits = dte_opencl_inits()
    // a second start must neither reinitialize OpenCL nor race the first:
    // two at once once corrupted Apple's OpenCL compiler
    async let a = engine.startOpenCLAsync()
    async let b = engine.startOpenCLAsync()
    let (ra, rb) = await (a, b)
    #expect(ra == Fixture.openCL && rb == Fixture.openCL)
    #expect(dte_opencl_inits() == inits)
    #expect(inits == (Fixture.openCL ? 1 : 0))
  }

  @Test func startAndOpenAsync() async throws {
    _ = Fixture.engine
    // dte_init is idempotent, so this returns the running engine
    let engine = try await Engine.start(root: Fixture.repo.appending(path: "build").path,
                                        configDirectory: Fixture.scratch.appending(path: "config").path,
                                        library: ":memory:")
    #expect(await engine.startOpenCLAsync() == Fixture.openCL)
    let session = try #require(await engine.openAsync(path: Fixture.raw))
    session.setViewport(width: 400, height: 300)
    #expect(session.render() != nil)
  }

  @Test func openAsyncOfMissingFileIsNil() async {
    #expect(await Fixture.engine.openAsync(path: "/nonexistent.cr2") == nil)
  }
}
