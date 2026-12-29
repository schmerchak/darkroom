import CDTEngine
import Foundation
import Synchronization
import Testing
@testable import DarktableKit

/// darktable can be started once per process, so every test shares one engine
enum Fixture {
  static let repo = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  static let scratch = folder("dtengine-tests")

  /// a folder of this process, removed as it exits. one of a process that
  /// crashed is removed by the next that asks for a folder of the name
  static func folder(_ name: String) -> URL {
    let all = FileManager.default.temporaryDirectory
    for left in (try? FileManager.default.contentsOfDirectory(atPath: all.path)) ?? [] where left.hasPrefix(name + "-") {
      guard let pid = pid_t(left.dropFirst(name.count + 1)), pid > 0, kill(pid, 0) != 0, errno == ESRCH else { continue }
      try? FileManager.default.removeItem(at: all.appending(path: left))
    }
    let url = all.appending(path: "\(name)-\(getpid())")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    folders.withLock { $0.append(url) }
    return url
  }
  private static let folders: Mutex<[URL]> = {
    atexit { for url in Fixture.folders.withLock({ $0 }) { try? FileManager.default.removeItem(at: url) } }
    return Mutex([])
  }()

  /// preferences of their own for one test. their file is in the scratch
  /// folder: one of a named suite stays in the user's Library/Preferences,
  /// even with its domain removed
  static func defaults() -> UserDefaults { UserDefaults(suiteName: suite())! }
  static func suite() -> String { scratch.appending(path: "defaults-\(UUID().uuidString)").path }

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

  // started on the main thread, where it may prepare itself (StartupTests
  // has the app's way); the tests then render on the GPU as the app does
  @MainActor static let engine: Engine = {
    let config = scratch.appending(path: "config")
    try! FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    // Security uses sqlite too. first, as in the app, it would leave the
    // library's connection without locks, and the engine then does not start
    _ = GuardedFolders.current()
    let engine = try! Engine(root: repo.appending(path: "build").path,
                             configDirectory: config.path,
                             library: ":memory:")
    openCL = engine.startOpenCL()
    return engine
  }()
  nonisolated(unsafe) static var openCL = false
}

extension ParamRules.Context {
  /// a module as listed but for `changed`, with nothing else known unless given
  init(_ module: ModuleInfo, _ changed: [String: Double] = [:], image: ImageTraits, pipe: PipeOrder? = nil,
       others: [String: [ParamRules.OtherModule]] = [:]) {
    self.init(module, values: module.values.merging(changed) { $1 }, image: image, pipe: pipe, others: others, film: nil)
  }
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

/// mean of the RGB channels within a rectangle of the frame's pixels
func meanLevel(_ frame: Frame, _ rect: CGRect) -> Double {
  let px = frame.pixels
  let x0 = max(0, Int(rect.minX)), x1 = min(frame.width, Int(rect.maxX))
  let y0 = max(0, Int(rect.minY)), y1 = min(frame.height, Int(rect.maxY))
  var sum = 0.0, n = 0
  for y in y0..<max(y0, y1) {
    for x in x0..<max(x0, x1) {
      let i = (y * frame.width + x) * 4
      sum += Double(px[i] + px[i + 1] + px[i + 2])
      n += 3
    }
  }
  return n > 0 ? sum / Double(n) : 0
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

  @Test func aStoredValueIsTheOneTheFieldHolds() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    #expect(session.store(op: "exposure", field: "exposure", value: 1.25) == 1.25)
    #expect(session.store(op: "exposure", field: "exposure", value: 1e300) == 18)
    #expect(session.store(op: "exposure", field: "exposure", value: -.infinity) == -18)
    #expect(session.get(op: "exposure", field: "exposure") == -18)
    // an int rounds as it is written; past the type it is held to it
    #expect(session.store(op: "crop", field: "ratio_d", value: 2.6) == 3)
    #expect(session.store(op: "crop", field: "ratio_d", value: 1e300) == Double(Int32.max))
    #expect(session.store(op: "crop", field: "ratio_d", value: -1e300) == Double(Int32.min))
    #expect(session.store(op: "exposure", field: "compensate_exposure_bias", value: 0.5) == 1)
    // what no field can hold is refused, and the queued value stays
    #expect(session.store(op: "exposure", field: "exposure", value: .nan) == nil)
    #expect(session.get(op: "exposure", field: "exposure") == -18)
    #expect(session.store(op: "exposure", field: "mode", value: 99) == nil)
    #expect(session.store(op: "exposure", field: "no_such_field", value: 1) == nil)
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

  @Test func fitFrameIsTheWholeImage() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    let frame = try #require(session.render())
    let r = frame.region
    #expect(r.isWhole)
    #expect(r.width == frame.width && r.height == frame.height)
    #expect(abs(r.scale - min(800 / Double(r.imageWidth), 600 / Double(r.imageHeight))) < 1e-4)
  }

  /// the region rendered at actual size shows what the fitted render shows
  /// at the same place, and only that part
  @Test func zoomRendersTheRegionAtItsScale() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    let fit = try #require(session.render())
    let size = fit.region.imageSize
    session.setZoom(.region(scale: 1, x: 0.3, y: 0.6))
    let zoomed = try #require(session.render())
    let r = zoomed.region
    #expect(r.scale == 1)
    #expect(r.imageSize == size)
    // the viewport's worth, and darktable's border of a pixel or two
    #expect(zoomed.width >= 800 && zoomed.width <= 804)
    #expect(zoomed.height >= 600 && zoomed.height <= 604)
    #expect(abs(r.imageRect.midX - 0.3 * size.width) <= 1)
    #expect(abs(r.imageRect.midY - 0.6 * size.height) <= 1)

    // the middle of the region, averaged in both renders
    let area = r.imageRect.insetBy(dx: r.imageRect.width / 4, dy: r.imageRect.height / 4)
    let inZoomed = meanLevel(zoomed, area.offsetBy(dx: -r.imageRect.minX, dy: -r.imageRect.minY))
    let s = fit.region.scale
    let inFit = meanLevel(fit, CGRect(x: area.minX * s, y: area.minY * s, width: area.width * s, height: area.height * s))
    let elsewhere = meanLevel(fit, CGRect(x: area.minX * s + 200, y: area.minY * s - 150, width: area.width * s, height: area.height * s))
    #expect(abs(inZoomed - inFit) < 0.05 * inFit)
    // the comparison can tell places apart
    #expect(abs(elsewhere - inFit) > 0.1 * inFit)
  }

  @Test func zoomIsClampedToTheImage() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    _ = try #require(session.render())
    session.setZoom(.region(scale: 1, x: 0, y: 1))
    let frame = try #require(session.render())
    #expect(frame.region.x == 0)
    #expect(frame.region.y + frame.height == frame.region.imageHeight)
  }

  /// the pass after a zoom renders the region the next edit does, so that
  /// the edit starts from what the zoom left in the pipe's cache. darktable
  /// renders a zoom's pass larger by darkroom/ui/anticipate_move, and the
  /// first edit after it then started over from the raw
  @Test func theEditAfterAZoomRendersTheZoomsRegion() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    _ = try #require(session.render())
    session.setZoom(.region(scale: 1, x: 0.3, y: 0.6))
    let zoomed = try #require(session.render())
    session.set(op: "exposure", field: "exposure", value: 1.5)
    let edited = try #require(session.render())
    #expect(edited.region == zoomed.region)
  }

  @Test func editWhileZoomedRendersTheRegionOnly() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    _ = try #require(session.render())
    session.setZoom(.region(scale: 0.5, x: 0.5, y: 0.5))
    let zoomed = try #require(session.render())
    session.set(op: "exposure", field: "exposure", value: 1.5)
    let edited = try #require(session.render())
    #expect(edited.region.scale == 0.5)
    #expect(edited.width <= 1000 && edited.height <= 750)
    #expect(abs(edited.region.imageRect.midX - zoomed.region.imageRect.midX) <= 2)
    #expect(meanLevel(edited) > meanLevel(zoomed))
    // and back to fit
    session.setZoom(.fit)
    let fit = try #require(session.render())
    #expect(fit.region.isWhole)
  }

  /// a draft renders the same view at a fraction of the resolution: the
  /// whole image at fit, smaller, and back at full size after
  @Test func draftRendersTheViewSmaller() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    let fit = try #require(session.render())
    session.setDraft(0.5)
    let draft = try #require(session.render())
    #expect(draft.region.isWhole)
    #expect(abs(draft.region.scale - fit.region.scale / 2) < 1e-3)
    #expect(abs(draft.width - fit.width / 2) <= 2 && abs(draft.height - fit.height / 2) <= 2)
    #expect(abs(meanLevel(draft) - meanLevel(fit)) < 0.03 * meanLevel(fit))
    // an edit renders at the draft's size until the draft ends
    session.set(op: "exposure", field: "exposure", value: 1.5)
    let edited = try #require(session.render())
    #expect(edited.width == draft.width)
    #expect(meanLevel(edited) > meanLevel(draft))
    session.setDraft(1)
    let full = try #require(session.render())
    #expect(full.width == fit.width && full.height == fit.height)
    #expect(abs(meanLevel(full) - meanLevel(edited)) < 0.03 * meanLevel(full))
  }

  /// zoomed, a draft covers the region the full render does
  @Test func draftWhileZoomedCoversTheSameRegion() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    _ = try #require(session.render())
    session.setZoom(.region(scale: 1, x: 0.3, y: 0.6))
    let zoomed = try #require(session.render())
    session.setDraft(0.5)
    let draft = try #require(session.render())
    #expect(abs(draft.region.scale - 0.5) < 1e-3)
    #expect(abs(draft.region.imageRect.midX - zoomed.region.imageRect.midX) <= 2)
    #expect(abs(draft.region.imageRect.midY - zoomed.region.imageRect.midY) <= 2)
    #expect(abs(draft.region.imageRect.width - zoomed.region.imageRect.width) <= 4)
    #expect(draft.width <= zoomed.width / 2 + 2)
  }

  /// drafts render on a pipe of their own, so that they leave the full
  /// pipe's cache alone. both must render the same edit: after a drag of
  /// every kind of change, each pipe's modules hold the same params and
  /// enabled state, whichever rendered last
  @Test func draftAndFullPipesStayInStep() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    _ = try #require(session.render())
    func draft(_ edit: () -> Void) throws {
      session.setDraft(0.25)
      edit()
      _ = try #require(session.render())
    }
    func full() throws -> Frame {
      session.setDraft(1)
      return try #require(session.render())
    }
    // a slider drag, then the settled frame
    for ev in stride(from: 0.2, through: 1.6, by: 0.2) {
      try draft { session.set(op: "exposure", field: "exposure", value: ev) }
    }
    _ = try full()
    #expect(session.pipeState(draft: true) == session.pipeState(draft: false))
    // a batch, as switching spektrafilm on is: the film, and the view
    // transform it replaces switched off
    let doubleX = Double(Engine.spektrafilmStockHash(SpektrafilmPack.defaultFilmStock))
    // where undo goes back to, queued with the edit, as the app's undo does
    var beforeFilm: EditSession.Checkpoint?
    try draft {
      session.batch {
        beforeFilm = session.checkpoint()
        session.setEnabled(op: "spektrafilm", true)
        session.set(op: "spektrafilm", field: "film_hash", value: doubleX)
        session.setEnabled(op: "sigmoid", false)
      }
    }
    // a module off and on again, and several modules in a row, which
    // starts new history items
    try draft { session.setEnabled(op: "exposure", false) }
    try draft { session.setEnabled(op: "exposure", true) }
    try draft { session.set(op: "exposure", field: "black", value: 0.01) }
    try draft { session.set(op: "colorbalancergb", field: "chroma_global", value: 0.2) }
    // a reset: every setting back to its default, in one batch
    try draft {
      session.batch {
        session.set(op: "exposure", field: "exposure", value: 0.7)
        session.set(op: "exposure", field: "black", value: -0.000244140625)
      }
    }
    // another film, then the settled frame
    let other = Double(Engine.spektrafilmStockHash("kodak_portra_400"))
    try draft { session.set(op: "spektrafilm", field: "film_hash", value: other) }
    let settled = try full()
    let fullState = session.pipeState(draft: false)
    try draft {}
    #expect(!fullState.isEmpty)
    #expect(session.pipeState(draft: true) == fullState)
    #expect(fullState.contains { $0.op == "spektrafilm" && $0.enabled })
    #expect(fullState.contains { $0.op == "sigmoid" && !$0.enabled })
    // and they look alike
    let last = try #require(session.render())
    #expect(abs(meanLevel(last) - meanLevel(settled)) < 0.03 * meanLevel(settled))

    // undo back to before the film, drafting, then the settled frame;
    // then redo. each pipe follows a restored history as it follows edits
    let end = session.checkpoint()
    let back = try #require(beforeFilm)
    try draft { session.restore(back) }
    _ = try full()
    let undone = session.pipeState(draft: false)
    try draft {}
    #expect(session.pipeState(draft: true) == undone)
    #expect(undone.contains { $0.op == "spektrafilm" && !$0.enabled })
    #expect(undone.contains { $0.op == "sigmoid" && $0.enabled })
    try draft { session.restore(end) }
    let redone = try full()
    #expect(session.pipeState(draft: false) == fullState)
    try draft {}
    #expect(session.pipeState(draft: true) == fullState)
    #expect(abs(meanLevel(redone) - meanLevel(settled)) < 0.03 * meanLevel(settled))
  }

  /// the full-resolution frame after a drag starts where the image is
  /// first at the view's scale, which the full pipe kept: not from the
  /// raw, though the drag's module was not edited at its previous pass
  @Test func theFrameAfterADragStartsFromTheCache() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    let clock = ContinuousClock()
    var start = clock.now
    _ = try #require(session.render())
    let first = clock.now - start
    // a second pass, so that the hint comes from the nodes the first left
    // (theFirstDragAfterOpeningSettlesFromTheCache covers the first pass)
    session.set(op: "colorbalancergb", field: "chroma_global", value: 0.1)
    _ = try #require(session.render())
    session.setDraft(0.25)
    for ev in stride(from: 0.2, through: 1.0, by: 0.2) {
      session.set(op: "exposure", field: "exposure", value: ev)
      _ = try #require(session.render())
    }
    session.setDraft(1)
    start = clock.now
    _ = try #require(session.render())
    let settled = clock.now - start
    #expect(settled < first / 2, "settled in \(settled), first pass \(first)")
  }

  // the first pass has no nodes yet to tell which module follows the
  // scaling; it must keep the scaled image all the same, or the first drag
  // after opening an image settles from the raw (F34: 400 ms on the ARW,
  // where later drags take 210)
  @Test func theFirstDragAfterOpeningSettlesFromTheCache() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    let clock = ContinuousClock()
    var start = clock.now
    _ = try #require(session.render())
    let first = clock.now - start
    session.setDraft(0.25)
    for ev in stride(from: 0.2, through: 1.0, by: 0.2) {
      session.set(op: "exposure", field: "exposure", value: ev)
      _ = try #require(session.render())
    }
    session.setDraft(1)
    start = clock.now
    _ = try #require(session.render())
    let settled = clock.now - start
    #expect(settled < first / 2, "settled in \(settled), first pass \(first)")
  }

  @Test func openAsyncOfMissingFileIsNil() async {
    #expect(await Fixture.engine.openAsync(path: "/nonexistent.cr2") == nil)
  }
}
