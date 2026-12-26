import Foundation
import Metal
import Testing
@testable import DarktableKit

struct PhotoHistogramTests {
  let device = MTLCreateSystemDefaultDevice()!

  func texture(_ pixels: [SIMD4<Float>]) throws -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: pixels.count, height: 1,
                                                     mipmapped: false)
    let t = try #require(device.makeTexture(descriptor: d))
    t.replace(region: MTLRegionMake2D(0, 0, pixels.count, 1), mipmapLevel: 0, withBytes: pixels,
              bytesPerRow: 16 * pixels.count)
    return t
  }

  func histogram(_ pixels: [SIMD4<Float>]) throws -> PhotoHistogram {
    let binner = try #require(HistogramBinner(device: device))
    return try #require(binner.histogram(of: texture(pixels)))
  }

  func gray(_ v: Float) -> SIMD4<Float> { [v, v, v, 1] }

  @Test func eachPixelIsCountedAtItsSRGBCode() throws {
    // every code, as an 8-bit export would write it, plus values outside
    let codes = (0...255).map { gray(DisplayClipping.srgbDecode(Float($0) / 255)) }
    let all = try histogram(codes)
    for c in 0..<3 { #expect(all.channels[c] == [UInt32](repeating: 1, count: 256)) }

    let h = try histogram([[0.2140411, 0, 1, 1], [-1, 4, .nan, 1]])
    #expect(h.channels[0][128 - 1...128].reduce(0, +) == 1 && h.channels[0][0] == 1)
    #expect(h.channels[1][0] == 1 && h.channels[1][255] == 1)
    #expect(h.channels[2][255] == 1 && h.channels[2][0] == 1)
  }

  /// a flat photo of `pixels` with some that clip
  func clipped(highlights: UInt32 = 0, shadows: UInt32 = 0, of pixels: UInt32) -> ClippingEnds {
    var counts = [UInt32](repeating: 0, count: 770)
    for c in 0..<3 {
      counts[256 * c] = shadows
      counts[256 * c + 128] = pixels - highlights - shadows
      counts[256 * c + 255] = highlights
    }
    counts[768] = highlights
    counts[769] = shadows
    return PhotoHistogram(counts: counts).clipping
  }

  // a draft, and a 33 MP photo
  @Test(arguments: [240_000, 33_000_000] as [UInt32]) func aTriangleLightsAtAShareOfThePhoto(pixels: UInt32) {
    let share = pixels / 1000
    #expect(clipped(highlights: share, of: pixels) == .highlights)
    #expect(clipped(highlights: share - 1, of: pixels) == [])
    #expect(clipped(shadows: share, of: pixels) == .shadows)
    #expect(clipped(shadows: share - 1, of: pixels) == [])
    #expect(clipped(highlights: share, shadows: share, of: pixels) == .both)
    #expect(clipped(of: pixels) == [])
  }

  @Test func theTrianglesFollowDisplayClippingAtItsThresholds() throws {
    let hi = DisplayClipping.highlight, lo = DisplayClipping.shadow
    let samples: [SIMD4<Float>] = [
      gray(hi), gray(hi.nextDown), [hi, 0, 0, 1], [0.2, 0.2, hi.nextDown, 1], gray(lo), gray(lo.nextUp),
      [lo, lo, lo.nextUp, 1], gray(-1), gray(3), gray(0.5), [0.3, 0, 0, 1],
    ]
    for p in samples {
      let h = try histogram([gray(0.5), p])
      let expected: ClippingEnds = switch DisplayClipping.mark(p.x, p.y, p.z) {
      case .highlight: .highlights
      case .shadow: .shadows
      case .none: []
      }
      #expect(h.clipping == expected, "\(p)")
    }
    let both = try histogram([gray(0), gray(0), gray(1), gray(0.5)])
    #expect(both.shadows == 2 && both.highlights == 1 && both.clipping == .both)
  }

  func shape(_ channels: [[Int: UInt32]]) -> PhotoHistogram {
    var counts = [UInt32](repeating: 0, count: 770)
    for (c, bins) in channels.enumerated() { for (k, n) in bins { counts[256 * c + k] = n } }
    return PhotoHistogram(counts: counts)
  }

  @Test func aSpikeDoesNotFlattenTheRest() {
    let hill = Dictionary(uniqueKeysWithValues: (60...180).map { ($0, UInt32(100)) })
    let plain = shape([hill, hill, hill]).heights
    // black borders, a blown sky, and a flat gray one within the range
    var spiked = hill
    spiked[0] = 100_000
    spiked[255] = 50_000
    spiked[220] = 20_000
    let h = shape([spiked, hill, hill]).heights
    #expect(plain[0][120] == 1)
    #expect(h[1][120] > 0.6)
    #expect(h[0][0] == 1 && h[0][255] == 1 && h[0][220] == 1)
    #expect(h.joined().allSatisfy { $0 >= 0 && $0 <= 1 })
  }

  @Test func theScaleIsAShareOfThePixels() {
    let hill = Dictionary(uniqueKeysWithValues: (60...180).map { ($0, UInt32(1600)) })
    let draft = hill.mapValues { $0 / 16 }
    let full = shape([hill, hill, hill]), small = shape([draft, draft, draft])
    #expect(abs(full.scale - small.scale) < 1e-12)
    #expect(small.heights(at: full.scale) == small.heights)
    // half the scale: twice as high, cut off at the top
    #expect(small.heights(at: full.scale * 2)[0][120] == 0.5)
    #expect(small.heights(at: full.scale / 2)[0][120] == 1)
  }

  @Test func imagesOfFewCodesStillShow() {
    #expect(shape([[90: 10], [90: 10], [90: 10]]).heights[0][90] == 1)
    #expect(shape([[0: 10], [0: 10], [255: 10]]).heights[2][255] == 1)
    #expect(shape([[:], [:], [:]]).heights.joined().allSatisfy { $0 == 0 })
  }

  @Test func aBlackAndWhitePhotoIsOneGrayShape() {
    let size = CGSize(width: 255, height: 80)
    let hill = Dictionary(uniqueKeysWithValues: (60...180).map { ($0, UInt32(100)) })
    let gray = HistogramDrawing(shape([hill, hill, hill]), size: size)
    #expect(gray.neutral)
    #expect(gray.fills.indices.filter { gray.fills[$0] != nil } == [HistogramPart.gray.rawValue])

    let blue = Dictionary(uniqueKeysWithValues: (100...220).map { ($0, UInt32(100)) })
    let color = HistogramDrawing(shape([hill, hill, blue]), size: size)
    #expect(!color.neutral)
    // red and green without blue at the left, all three in the middle
    func holds(_ part: HistogramPart, _ x: Double) -> Bool {
      color.fills[part.rawValue]!.contains(CGPoint(x: x, y: 40))
    }
    #expect(holds(.yellow, 80) && !holds(.gray, 80) && holds(.gray, 140) && holds(.blue, 200) && !holds(.cyan, 200))
  }

  /// the shapes stand off the panel as the curves' histogram does. the
  /// panel: white, or 16% white on the dark inspector
  @Test func theColorsStandOffThePanel() {
    for dark in [true, false] {
      let panel = dark ? Contrast.RGB(hex: "#363636")! : Contrast.RGB(white: 1)
      for part in HistogramPart.allCases {
        #expect(Contrast.ratio(part.color(dark: dark), panel) >= CurveHistogramShape.Tint.contrast, "\(part) \(dark)")
      }
    }
  }

  @Test func theCanvasMarksOneEndAlone() {
    #expect(CanvasOverlay(marking: .highlights).clipping == 1)
    #expect(CanvasOverlay(marking: .shadows).clipping == 2)
    #expect(CanvasOverlay(clipping: true).clipping == 3)
  }
}

struct ExposureInfoTests {
  func texts(_ e: ExposureInfo) -> [String] { e.items.map(\.text) }

  @Test func theLineReadsAsLightrooms() {
    #expect(texts(.init(iso: 100, focalLength: 35, aperture: 2.8, shutter: 1 / 250.0))
      == ["ISO 100", "35 mm", "f/2.8", "1/250 s"])
    #expect(texts(.init(iso: 12800, focalLength: 4.25, aperture: 11, shutter: 30))
      == ["ISO 12800", "4.3 mm", "f/11", "30 s"])
    #expect(texts(.init(aperture: 4, shutter: 0.5)) == ["f/4", "1/2 s"])
    #expect(texts(.init(shutter: 0.4)) == ["0.4 s"])
    #expect(texts(.init(shutter: 1.3)) == ["1.3 s"])
  }

  @Test func whatThePhotoLacksIsLeftOut() {
    #expect(texts(.init()).isEmpty)
    #expect(texts(.init(iso: .nan, focalLength: 50, aperture: -1, shutter: .infinity)) == ["50 mm"])
  }
}

/// when it counts, and what
@MainActor struct LiveHistogramTests {
  @MainActor final class Shown { var readings: [LiveHistogram.Reading] = [] }
  final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var count: Int { lock.withLock { n } }
    func ask() { lock.withLock { n += 1 } }
  }
  let device = MTLCreateSystemDefaultDevice()!
  let shown = Shown()
  let asked = Asked()
  let live: LiveHistogram

  init() {
    live = LiveHistogram(device: device) { [asked] _ in asked.ask() } show: { [shown] _, r in shown.readings.append(r) }
    live.setSize(CGSize(width: 255, height: 80))
  }

  func flat(_ v: Float, extra: Float? = nil) throws -> MTLTexture {
    var pixels = [SIMD4<Float>](repeating: [v, v, v, 1], count: 64)
    if let extra { pixels[3] = [extra, extra, extra, 1] }
    return try PhotoHistogramTests().texture(pixels)
  }

  func idle() async { await until { live.isIdle } }

  @Test func nothingIsCountedWhileItIsNotShown() async throws {
    live.frame(try flat(0.5), edit: 1, draft: false, whole: true)
    live.frame(try flat(0.5), edit: 2, draft: false, whole: false)
    await idle()
    #expect(live.counted == 0 && asked.count == 0 && shown.readings.isEmpty)

    live.setActive(true)
    live.frame(try flat(0.5), edit: 2, draft: false, whole: true)
    await idle()
    #expect(live.counted == 1 && shown.readings.count == 1)

    live.setActive(false)
    live.frame(try flat(0.1), edit: 3, draft: false, whole: true)
    await idle()
    #expect(live.counted == 1 && shown.readings.count == 1)
  }

  // hidden before the count was shown, and shown again zoomed in: only a
  // region of the same edit comes
  @Test func hiddenAndShownAgainItIsOfTheLatestEdit() async throws {
    live.setActive(true)
    live.frame(try flat(0.5), edit: 1, draft: false, whole: true)
    // the main actor is not let go, so nothing is shown yet
    for _ in 0..<30_000 where live.counted == 0 { usleep(1000) }
    #expect(live.counted == 1)
    live.setActive(false)
    live.setActive(true)
    live.frame(try flat(0.1), edit: 1, draft: false, whole: false)
    await idle()
    #expect(shown.readings.count == 1 && asked.count == 0)
    // before it was even counted
    live.frame(try flat(0.7), edit: 2, draft: false, whole: true)
    live.setActive(false)
    live.setActive(true)
    live.frame(try flat(0.1), edit: 2, draft: false, whole: false)
    #expect(asked.count == 1 || live.counted == 2)
  }

  @Test func theLastOfManyFramesLands() async throws {
    live.setActive(true)
    for i in 1...50 { live.frame(try flat(Float(i) / 100), edit: UInt64(i), draft: false, whole: true) }
    live.frame(try flat(1), edit: 51, draft: false, whole: true)
    await idle()
    #expect(shown.readings.last?.histogram.channels[0][255] == 64)
    #expect(live.counted < 51)
    #expect(asked.count == 0)
  }

  @Test func zoomedInItAsksForTheWholeImageOnlyAfterAnEdit() async throws {
    live.setActive(true)
    live.frame(try flat(0.5), edit: 1, draft: false, whole: true)
    // a region of the same edit, dark, with a clipped speck that is much
    // of it: what is shown stays the whole image's, its triangles too
    live.frame(try flat(0.01, extra: 1), edit: 1, draft: false, whole: false)
    await idle()
    #expect(asked.count == 0 && live.counted == 1)
    let r = try #require(shown.readings.last)
    #expect(r.histogram.channels[0].firstIndex(of: 64) == 188)
    #expect(r.histogram.clipping == [])

    live.frame(try flat(0.01), edit: 2, draft: false, whole: false)
    live.frame(try flat(0.01), edit: 2, draft: false, whole: false)
    #expect(asked.count == 1 && live.wantsOverview)
    live.overview(nil)
    await idle()
    #expect(shown.readings.last?.histogram.clipping == [])
    // back at fit, the canvas's own frames do
    live.frame(try flat(0.2), edit: 2, draft: false, whole: true)
    await idle()
    #expect(asked.count == 1)
  }

  // MARK: the scale

  /// `codes` gray levels, as many pixels each: the fewer, the taller
  func levels(_ codes: Int, pixels: Int) throws -> MTLTexture {
    try PhotoHistogramTests().texture(grays(codes, pixels))
  }
  func grays(_ codes: Int, _ pixels: Int) -> [SIMD4<Float>] {
    (0..<pixels).map { i in
      let v = Float(pow((Double(100 + i % codes) / 255 + 0.055) / 1.055, 2.4))
      return [v, v, v, 1]
    }
  }
  func scale(_ codes: Int, pixels: Int) throws -> Double {
    try PhotoHistogramTests().histogram(grays(codes, pixels)).scale
  }
  var last: LiveHistogram.Reading? { shown.readings.last }

  @Test func aDraftKeepsTheScaleAndTheSettledFrameSetsIt() async throws {
    let wide = try scale(64, pixels: 4096), narrow = try scale(16, pixels: 4096)
    #expect(narrow > 1.5 * wide)
    live.setActive(true)
    live.frame(try levels(64, pixels: 4096), edit: 1, draft: false, whole: true)
    await idle()
    #expect(last?.scale == wide)
    // fewer pixels, a taller peak: the shape moves, the scale does not
    live.frame(try levels(16, pixels: 256), edit: 2, draft: true, whole: true)
    await idle()
    #expect(last?.scale == wide)
    #expect(last?.histogram.channels[0].reduce(0, +) == 256)
    #expect(last?.drawing.outline.boundingBox.height == 80)
    live.frame(try levels(16, pixels: 4096), edit: 2, draft: false, whole: true)
    await idle()
    #expect(last?.scale == narrow)
    // resized: drafts of the settled edit
    live.frame(try levels(32, pixels: 256), edit: 2, draft: true, whole: true)
    await idle()
    #expect(last?.scale == narrow)
  }

  @Test func theFirstFrameOfAPhotoSetsAScaleEvenADraft() async throws {
    live.setActive(true)
    live.frame(try levels(16, pixels: 256), edit: 1, draft: true, whole: true)
    await idle()
    #expect(last?.scale == (try scale(16, pixels: 256)))
    live.frame(try levels(64, pixels: 256), edit: 2, draft: true, whole: true)
    await idle()
    #expect(last?.scale == (try scale(16, pixels: 256)))
  }

  // a draft arrives before the settled frame is counted
  @Test func aSettledFrameSetsTheScaleThoughADraftReplacesIt() async throws {
    live.setActive(true)
    live.frame(try levels(64, pixels: 4096), edit: 1, draft: false, whole: true)
    await idle()
    // counted at once, so the two that follow wait for the interval
    live.frame(try levels(64, pixels: 256), edit: 2, draft: true, whole: true)
    live.frame(try levels(16, pixels: 4096), edit: 3, draft: false, whole: true)
    live.frame(try levels(32, pixels: 256), edit: 4, draft: true, whole: true)
    await idle()
    #expect(last?.histogram.channels[0].reduce(0, +) == 256)
    #expect(last?.scale == (try scale(16, pixels: 4096)))
  }

  /// zoomed in, what is counted is a small render, whether the edit has
  /// settled or not. it comes before the settled region, or after
  @Test(arguments: [true, false]) func zoomedInTheScaleFollowsOnceTheEditSettles(first: Bool) async throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 600, height: 400)
    _ = try #require(session.render())
    let region = try flat(0.1)
    live.setActive(true)
    live.frame(try levels(64, pixels: 4096), edit: .max, draft: false, whole: true)
    await idle()
    let before = try #require(last?.scale)
    let overview = try #require(session.renderOverview())
    live.frame(region, edit: overview.edit, draft: true, whole: false)
    if first {
      live.overview(overview)
      await idle()
      #expect(last?.scale == before)
      #expect(last?.histogram.scale != before)
      live.frame(region, edit: overview.edit, draft: false, whole: false)
    } else {
      live.frame(region, edit: overview.edit, draft: false, whole: false)
      live.overview(overview)
    }
    await idle()
    #expect(asked.count == 1)
    #expect(last?.scale == last?.histogram.scale && last?.scale != before)
  }

  // adjust shown in the middle of a drag, after edits it did not see
  @Test func shownDuringADragItEndsOnTheSettledScale() async throws {
    live.setActive(true)
    live.frame(try levels(64, pixels: 4096), edit: 1, draft: false, whole: true)
    await idle()
    live.setActive(false)
    live.frame(try levels(32, pixels: 4096), edit: 2, draft: false, whole: true)
    live.setActive(true)
    live.frame(try levels(16, pixels: 256), edit: 3, draft: true, whole: true)
    await idle()
    live.frame(try levels(16, pixels: 4096), edit: 3, draft: false, whole: true)
    await idle()
    #expect(last?.scale == (try scale(16, pixels: 4096)))
  }
}

@Suite(.serialized) @MainActor
struct OverviewTests {
  func histogram(_ frame: Frame) throws -> PhotoHistogram {
    let device = MTLCreateSystemDefaultDevice()!
    let texture = try #require(HistogramBinner.texture(of: frame, on: device))
    return try #require(HistogramBinner(device: device)?.histogram(of: texture))
  }

  func shares(_ h: PhotoHistogram, _ c: Int) -> [Double] {
    let total = Double(h.channels[c].reduce(0, +))
    return h.channels[c].map { Double($0) / total }
  }

  /// the frame at fit and the small render agree, so that the shape does
  /// not jump when an edit is made zoomed in
  func agree(_ a: PhotoHistogram, _ b: PhotoHistogram, _ what: String) {
    for c in 0..<3 {
      let x = shares(a, c), y = shares(b, c)
      let mean = { (p: [Double]) in p.enumerated().reduce(0) { $0 + Double($1.offset) * $1.element } }
      let overlap = zip(x, y).reduce(0) { $0 + min($1.0, $1.1) }
      #expect(abs(mean(x) - mean(y)) < 2, "\(what) \(c): \(mean(x)) and \(mean(y))")
      #expect(overlap > 0.9, "\(what) \(c): overlap \(overlap)")
    }
  }

  @Test func itIsTheWholeImageAtEveryZoom() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 600, height: 400)
    let fit = try #require(session.render())
    let overview = try #require(session.renderOverview())
    #expect(overview.edit == fit.edit)
    agree(try histogram(fit), try histogram(overview), "at fit")

    // zoomed into a corner and brightened there
    session.setZoom(.region(scale: 1, x: 0.1, y: 0.1))
    let region = try #require(session.render())
    #expect(!region.region.isWhole && region.edit == fit.edit)
    let ev = try #require(session.get(op: "exposure", field: "exposure"))
    #expect(session.set(op: "exposure", field: "exposure", value: ev + 1))
    let edited = try #require(session.render())
    #expect(edited.edit != fit.edit)
    let zoomed = try #require(session.renderOverview())
    #expect(zoomed.edit == edited.edit)

    session.setZoom(.fit)
    let after = try #require(session.render())
    #expect(after.edit == edited.edit)
    agree(try histogram(after), try histogram(zoomed), "edited")
    #expect(try histogram(zoomed) != histogram(overview))
  }

  @Test func theEngineSaysHowThePhotoWasTaken() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    #expect(session.exposure.items.count == 4, "\(session.exposure)")
  }
}
