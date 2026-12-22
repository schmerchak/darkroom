import DarktableKit
import Foundation
import Testing

/// what the curve graph draws from a histogram: darktable's own scaling
struct CurveHistogramShapeTests {
  func histogram(_ r: [Int: UInt32], _ g: [Int: UInt32] = [:], _ b: [Int: UInt32] = [:]) -> CurveHistogram {
    var bins = [UInt32](repeating: 0, count: 4 * CurveHistogram.binCount)
    for (k, v) in r { bins[4 * k] = v }
    for (k, v) in g { bins[4 * k + 1] = v }
    for (k, v) in b { bins[4 * k + 2] = v }
    return CurveHistogram(bins: bins)
  }

  @Test func theTallestBinReachesTheTopOnALogScale() {
    let h = histogram([10: 99, 20: 9, 30: 0])
    let heights = h.heights(of: [0])
    #expect(heights.count == 256)
    #expect(heights[10] == 1)
    // log(1 + 9) / log(1 + 99) = 0.5 (gui/draw.h dt_draw_histogram_8_linxlogy)
    #expect(abs(heights[20] - 0.5) < 1e-9)
    #expect(heights[30] == 0)
  }

  @Test func theFirstBinDoesNotSetTheScale() {
    // blacks clipped to bin 0 would flatten the rest: darktable's maximum
    // leaves it out (histogram.c _histogram_max) and the graph clips it
    let h = histogram([0: 10_000, 128: 99])
    let heights = h.heights(of: [0])
    #expect(heights[128] == 1)
    #expect(heights[0] == 1)
  }

  @Test func linkedChannelsAreTheirMean() {
    let h = histogram([50: 30], [50: 0], [50: 0, 60: 30])
    let heights = h.heights(of: [0, 1, 2], logarithmic: false)
    #expect(heights[50] == 1 && heights[60] == 1)
    #expect(h.heights(of: [1], logarithmic: false).allSatisfy { $0 == 0 })
  }

  @Test func anEmptyHistogramIsFlat() {
    #expect(histogram([:]).heights(of: [0]).allSatisfy { $0 == 0 })
  }

  @Test func theLayoutPicksChannelsAndTint() {
    // rgb curve linked: one curve for R, G and B; the three as one gray
    #expect(CurveLayout.rgbcurve.histogram(channel: 0, independent: false) == .init(channels: [0, 1, 2], tint: .neutral))
    #expect(CurveLayout.rgbcurve.histogram(channel: 2, independent: true) == .init(channels: [2], tint: .blue))
    #expect(CurveLayout.rgbcurve.histogram(channel: 0, independent: true) == .init(channels: [0], tint: .red))
    // tone curve's L, a and b are not colors of their own
    #expect(CurveLayout.tonecurve.histogram(channel: 0, independent: false) == .init(channels: [0], tint: .neutral))
    #expect(CurveLayout.tonecurve.histogram(channel: 1, independent: true) == .init(channels: [1], tint: .neutral))
  }
}

/// the engine's copy of the histogram the full pipe collects
@Suite(.serialized) @MainActor
struct CurveHistogramEngineTests {
  /// a full-resolution pass, then the histograms, as the render loop has
  /// them once changes stop
  func settle(_ session: EditSession) throws {
    _ = try #require(session.render())
    session.renderHistograms()
  }

  /// darktable's binning of the module's input, from the input itself
  func binned(_ input: PixelBuffer, channel: Int, scale: Float, shift: Float) -> [Double] {
    var bins = [Double](repeating: 0, count: 256)
    for i in stride(from: 0, to: input.pixels.count, by: 4) {
      let v = (input.pixels[i + channel] + shift) * scale * 255
      bins[Int(min(max(v, 0), 255))] += 1
    }
    let total = bins.reduce(0, +)
    return bins.map { $0 / total }
  }

  func normalized(_ h: CurveHistogram, _ channel: Int) -> [Double] {
    let c = (0..<256).map { Double(h.bins[4 * $0 + channel]) }
    let total = c.reduce(0, +)
    return c.map { $0 / total }
  }

  func mean(_ p: [Double]) -> Double { p.enumerated().reduce(0) { $0 + Double($1.offset) * $1.element } }

  @Test func rgbCurvesHistogramIsItsInput() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 600, height: 400)
    // off, it has none, as darktable draws none
    try settle(session)
    #expect(session.histogram(op: "rgbcurve") == nil)

    #expect(session.setEnabled(op: "rgbcurve", true))
    let before = session.histogramSerial
    try settle(session)
    let h = try #require(session.histogram(op: "rgbcurve"))
    #expect(session.histogramSerial != before)
    // every pixel of the pass is counted once per channel
    let counts = (0..<3).map { c in (0..<256).reduce(0) { $0 + Int(h.bins[4 * $1 + c]) } }
    #expect(counts[0] > 100_000 && counts[0] == counts[1] && counts[1] == counts[2])

    // the same shape as the module's input, binned 0-1 per channel
    // (histogram.c _bin_rgb), from a pass of its own at another size
    let input = try #require(session.moduleInput(op: "rgbcurve", maxSize: 600))
    for c in 0..<3 {
      let mine = binned(input, channel: c, scale: 1, shift: 0)
      let engine = normalized(h, c)
      #expect(abs(mean(mine) - mean(engine)) < 2, "channel \(c): \(mean(mine)) vs \(mean(engine))")
      // the distributions overlap almost entirely
      let overlap = zip(mine, engine).reduce(0) { $0 + min($1.0, $1.1) }
      #expect(overlap > 0.9, "channel \(c): overlap \(overlap)")
    }
  }

  @Test func draftsLeaveItAndFullPassesMoveIt() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 600, height: 400)
    #expect(session.setEnabled(op: "rgbcurve", true))
    try settle(session)
    let start = try #require(session.histogram(op: "rgbcurve"))
    let serial = session.histogramSerial

    // a curve point dragged: the full pass after it bins the same input
    #expect(session.set(op: "rgbcurve", field: "curve_nodes[0][1].y", value: 0.8))
    try settle(session)
    #expect(session.histogram(op: "rgbcurve") == start)
    #expect(session.histogramSerial == serial)

    // exposure raised on a draft: the curve's input moved, but drafts
    // collect nothing, nor does the frame without renderHistograms()
    let ev = try #require(session.get(op: "exposure", field: "exposure"))
    session.setDraft(0.25)
    #expect(session.set(op: "exposure", field: "exposure", value: ev + 2))
    _ = try #require(session.render())
    #expect(session.histogram(op: "rgbcurve") == start)
    #expect(session.histogramSerial == serial)

    // the settled pass brings it: two stops brighter, it moves up
    session.setDraft(1)
    try settle(session)
    let brighter = try #require(session.histogram(op: "rgbcurve"))
    #expect(session.histogramSerial != serial)
    #expect(mean(normalized(brighter, 1)) > mean(normalized(start, 1)) + 10)
  }

  @Test func compensatedMiddleGrayMovesTheBinsAsTheAxis() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 600, height: 400)
    #expect(session.setEnabled(op: "rgbcurve", true))
    try settle(session)
    let linear = try #require(session.histogram(op: "rgbcurve"))
    #expect(session.set(op: "rgbcurve", field: "compensate_middle_grey", value: 1))
    try settle(session)
    let compensated = try #require(session.histogram(op: "rgbcurve"))
    // Lab lightness lifts the shadows: 18% gray goes to the center
    let mid = try #require(session.middleGrey(op: "rgbcurve", [mean(normalized(linear, 1)) / 255], compensate: true))
    #expect(mean(normalized(compensated, 1)) > mean(normalized(linear, 1)) + 10)
    // a rough check of the mapping: the mean of mapped values lies below
    // the mapped mean (concave), but in its neighborhood
    #expect(abs(mean(normalized(compensated, 1)) - mid[0] * 255) < 40)
  }

  @Test func toneCurvesHistogramIsLabLightness() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 600, height: 400)
    #expect(session.setEnabled(op: "tonecurve", true))
    try settle(session)
    let h = try #require(session.histogram(op: "tonecurve"))
    // its input in Lab, as the module takes it: L 0-100, a and b
    // -128-128 (histogram.c _bin_Lab)
    let input = try #require(session.moduleInput(op: "tonecurve", maxSize: 600))
    let checks = [(0, Float(1) / 100, Float(0)), (1, Float(1) / 256, Float(128)), (2, Float(1) / 256, Float(128))]
    for (c, scale, shift) in checks {
      let mine = binned(input, channel: c, scale: scale, shift: shift)
      let engine = normalized(h, c)
      #expect(abs(mean(mine) - mean(engine)) < 2, "channel \(c): \(mean(mine)) vs \(mean(engine))")
      let overlap = zip(mine, engine).reduce(0) { $0 + min($1.0, $1.1) }
      #expect(overlap > 0.9, "channel \(c): overlap \(overlap)")
    }
    // switched off, it has none
    #expect(session.setEnabled(op: "tonecurve", false))
    try settle(session)
    #expect(session.histogram(op: "tonecurve") == nil)
  }

  /// the darkest quarter-size corner of the image, by the curve's input
  func darkestCorner(_ session: EditSession) throws -> (x: Double, y: Double) {
    var best: (x: Double, y: Double, mean: Double)?
    for (x, y) in [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)] {
      let area = CGRect(x: x * 0.75, y: y * 0.75, width: 0.25, height: 0.25)
      let input = try #require(session.moduleInput(op: "rgbcurve", area: area, maxSize: 300))
      let m = mean(binned(input, channel: 1, scale: 1, shift: 0))
      if best == nil || m < best!.mean { best = (x, y, m) }
    }
    return (best!.x, best!.y)
  }

  @Test func zoomedIntoADarkCornerItStillShowsTheWholeImage() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 600, height: 400)
    #expect(session.setEnabled(op: "rgbcurve", true))
    // a bright image: two stops up
    let ev = try #require(session.get(op: "exposure", field: "exposure"))
    #expect(session.set(op: "exposure", field: "exposure", value: ev + 2))
    let fit = try #require(session.render()).region
    session.renderHistograms()
    let fitted = try #require(session.histogram(op: "rgbcurve"))

    // a quarter of the image's width and height in view
    let corner = try darkestCorner(session)
    session.setZoom(.region(scale: 4 * fit.scale, x: 0.125 + 0.75 * corner.x, y: 0.125 + 0.75 * corner.y))
    let frame = try #require(session.render())
    session.renderHistograms()
    #expect(!frame.region.isWhole)
    // what the zoomed pass shows is much darker than the whole
    let r = frame.region
    let w = Double(r.imageWidth) * r.scale, h = Double(r.imageHeight) * r.scale
    let shown = CGRect(x: Double(r.x) / w, y: Double(r.y) / h, width: Double(r.width) / w, height: Double(r.height) / h)
    let region = try #require(session.moduleInput(op: "rgbcurve", area: shown, maxSize: 600))
    let regionMean = mean(binned(region, channel: 1, scale: 1, shift: 0))
    #expect(regionMean < mean(normalized(fitted, 1)) - 10, "region \(regionMean) vs whole \(mean(normalized(fitted, 1)))")

    // the histogram is still the whole image's, as at fit
    let zoomed = try #require(session.histogram(op: "rgbcurve"))
    for c in 0..<3 {
      #expect(abs(mean(normalized(zoomed, c)) - mean(normalized(fitted, c))) < 1)
      let overlap = zip(normalized(zoomed, c), normalized(fitted, c)).reduce(0) { $0 + min($1.0, $1.1) }
      #expect(overlap > 0.97, "channel \(c): overlap \(overlap)")
    }
  }

  @Test func anEditWhileZoomedUpdatesTheWholeImagesHistogram() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 600, height: 400)
    #expect(session.setEnabled(op: "rgbcurve", true))
    try settle(session)
    let fit = try #require(session.render()).region
    let corner = try darkestCorner(session)
    session.setZoom(.region(scale: 4 * fit.scale, x: 0.125 + 0.75 * corner.x, y: 0.125 + 0.75 * corner.y))
    try settle(session)
    let before = try #require(session.histogram(op: "rgbcurve"))
    let serial = session.histogramSerial

    // a pan alone leaves it as it was, without a pass
    session.setZoom(.region(scale: 4 * fit.scale, x: 0.875 - 0.75 * corner.x, y: 0.125 + 0.75 * corner.y))
    _ = try #require(session.render())
    #expect(!session.renderHistograms())
    #expect(session.histogramSerial == serial)

    let ev = try #require(session.get(op: "exposure", field: "exposure"))
    #expect(session.set(op: "exposure", field: "exposure", value: ev + 2))
    // not before the change's frame
    #expect(!session.renderHistograms())
    _ = try #require(session.render())
    #expect(session.renderHistograms())
    #expect(session.histogramSerial != serial)
    let after = try #require(session.histogram(op: "rgbcurve"))
    #expect(mean(normalized(after, 1)) > mean(normalized(before, 1)) + 10)
    // and it is the whole input's, as it now stands
    let input = try #require(session.moduleInput(op: "rgbcurve", maxSize: 600))
    for c in 0..<3 {
      let mine = binned(input, channel: c, scale: 1, shift: 0)
      let engine = normalized(after, c)
      #expect(abs(mean(mine) - mean(engine)) < 2, "channel \(c): \(mean(mine)) vs \(mean(engine))")
      let overlap = zip(mine, engine).reduce(0) { $0 + min($1.0, $1.1) }
      #expect(overlap > 0.9, "channel \(c): overlap \(overlap)")
    }
  }

  /// the pass runs beside render(): instances added, moved and removed,
  /// and an undo, while one runs, wait for it, and the pipes stay in step
  @Test func instancesAndUndoDuringAPassWaitForIt() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 600, height: 400)
    #expect(session.setEnabled(op: "rgbcurve", true))
    try settle(session)
    let start = session.checkpoint()
    let ev = try #require(session.get(op: "exposure", field: "exposure"))
    for round in 0..<6 {
      // a change the pass has not seen, so that it runs
      session.set(op: "exposure", field: "exposure", value: ev + 0.1 * Double(round + 1))
      _ = try #require(session.render())
      let done = DispatchSemaphore(value: 0)
      Thread {
        session.renderHistograms()
        done.signal()
      }.start()
      switch round % 3 {
      case 0: #expect(session.newInstance(op: "rgbcurve", duplicate: true))
      case 1: #expect(session.moveInstance(op: "rgbcurve", instance: 1, later: false))
      default: #expect(session.deleteInstance(op: "rgbcurve", instance: 1))
      }
      _ = try #require(session.render())
      done.wait()
    }
    session.restore(start)
    let done = DispatchSemaphore(value: 0)
    session.set(op: "exposure", field: "exposure", value: ev + 1)
    _ = try #require(session.render())
    Thread {
      session.renderHistograms()
      done.signal()
    }.start()
    session.restore(start)
    _ = try #require(session.render())
    done.wait()
    // the pass after them has the edit as it stands: one curve instance,
    // at the starting exposure
    session.renderHistograms()
    let h = try #require(session.histogram(op: "rgbcurve"))
    #expect(session.histogram(op: "rgbcurve", instance: 1) == nil)
    let input = try #require(session.moduleInput(op: "rgbcurve", maxSize: 600))
    let mine = binned(input, channel: 1, scale: 1, shift: 0)
    #expect(abs(mean(mine) - mean(normalized(h, 1))) < 2)
  }
}

/// the fill stands off the panel alike in every tint and appearance, and
/// stays a backdrop: low opacity, leaving the curve and grid ahead of it
struct CurveHistogramFillTests {
  let panels = (light: Contrast.RGB(white: 0.9), dark: Contrast.RGB(white: 0.25))

  @Test func everyTintReachesTheSameSoftContrast() {
    for tint in [CurveHistogramShape.Tint.neutral, .red, .green, .blue] {
      for (dark, panel) in [(false, panels.light), (true, panels.dark)] {
        let a = tint.alpha(over: panel, dark: dark)
        let fill = Contrast.over(tint.color(dark: dark), alpha: a, panel)
        let r = Contrast.ratio(fill, panel)
        #expect(abs(r - CurveHistogramShape.Tint.contrast) < 0.01, "\(tint) dark \(dark): \(r)")
        #expect(a < 0.6, "\(tint) dark \(dark): alpha \(a)")
      }
    }
  }

  @Test func theCurveStaysAheadOfTheFill() {
    // the curve is drawn in the label color, black or white
    for tint in [CurveHistogramShape.Tint.neutral, .red, .green, .blue] {
      for (dark, panel) in [(false, panels.light), (true, panels.dark)] {
        let fill = Contrast.over(tint.color(dark: dark), alpha: tint.alpha(over: panel, dark: dark), panel)
        let line = Contrast.RGB(white: dark ? 1 : 0)
        #expect(Contrast.ratio(line, fill) >= 4.5, "\(tint) dark \(dark)")
      }
    }
  }
}

/// the histogram pass runs after the sharp frame, beside the render
/// thread: an edit that arrives during it must not wait for it. measured on
/// the user's ARW at the bench's viewport, after a white balance change, so
/// that the pass starts from the raw, as the costliest do. the edit is an
/// exposure change, whose draft is quick, arriving at several points of
/// the pass: while it synchronizes with the history, and while it runs
@Suite(.serialized, .enabled(if: SonyFixture.present, "examples/_FER2603.ARW is not there")) @MainActor
struct CurveHistogramLatencyTests {
  static func ms(_ d: Duration) -> Double {
    Double(d.components.seconds) * 1e3 + Double(d.components.attoseconds) / 1e15
  }

  /// the sharp frame after a white balance change, then an exposure
  /// change's draft, `after` ms into the histogram pass, or with no pass
  /// beside it (nil). the draft's time from the edit, and the pass's
  func draft(_ session: EditSession, after: Double?, step: Int) throws -> (draft: Double, pass: Double) {
    let red = try #require(session.get(op: "temperature", field: "red"))
    // a value of its own each time: one the pipe saw before comes from its
    // cache
    session.set(op: "temperature", field: "red", value: red * (step % 2 == 0 ? 1.004 : 1 / 1.002))
    let ev = try #require(session.get(op: "exposure", field: "exposure"))
    // dragged, as a slider is: the draft pipe has seen it. then exposure,
    // whose input the draft pipe keeps from then on
    session.setDraft(0.25)
    _ = try #require(session.render())
    session.set(op: "exposure", field: "exposure", value: ev + 0.001 * Double(step))
    _ = try #require(session.render())
    session.setDraft(1)
    _ = try #require(session.render())
    let clock = ContinuousClock()
    let edit = {
      session.set(op: "exposure", field: "exposure", value: ev + 0.001 * Double(step) + 0.05)
      session.setDraft(0.25)
    }
    guard let after else {
      let pass = Self.ms(clock.measure { session.renderHistograms() })
      edit()
      return (Self.ms(clock.measure { _ = session.render() }), pass)
    }
    let started = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var pass = 0.0
    let thread = Thread {
      started.signal()
      pass = Self.ms(ContinuousClock().measure { session.renderHistograms() })
      done.signal()
    }
    // as the app's HistogramLoop
    thread.qualityOfService = .background
    thread.start()
    started.wait()
    if after > 0 { Thread.sleep(forTimeInterval: after / 1000) }
    edit()
    let took = Self.ms(clock.measure { _ = session.render() })
    done.wait()
    return (took, pass)
  }

  @Test func anEditDuringAHistogramPassIsNotHeldUpByIt() throws {
    let session = try #require(Fixture.engine.open(path: SonyFixture.raw))
    session.setViewport(width: 900, height: 600)
    _ = try #require(session.render())
    #expect(session.setEnabled(op: "rgbcurve", true))
    _ = try #require(session.render())
    session.renderHistograms()
    var step = 0
    func next(_ after: Double?) throws -> (draft: Double, pass: Double) {
      step += 1
      return try draft(session, after: after, step: step)
    }
    // the drafts' first passes start from the raw
    for _ in 0..<2 { _ = try next(nil) }
    var alone: [Double] = [], passes: [Double] = []
    var during: [(after: Double, draft: Double)] = []
    for _ in 0..<2 {
      for after in [0.0, 4, 10, 20, 35] {
        let a = try next(nil)
        alone.append(a.draft)
        passes.append(a.pass)
        during.append((after, try next(after).draft))
      }
    }
    let typical = alone.sorted()[alone.count / 2]
    let worst = during.max { $0.draft < $1.draft }!
    print(String(format: "histogram latency: pass %.1f-%.1f ms; draft alone %.1f-%.1f ms (median %.1f)",
                 passes.min()!, passes.max()!, alone.min()!, alone.max()!, typical))
    for after in [0.0, 4, 10, 20, 35] {
      let d = during.filter { $0.after == after }.map(\.draft)
      print(String(format: "histogram latency: edit %2.0f ms into the pass: draft %.1f-%.1f ms", after, d.min()!, d.max()!))
    }
    // an edit that lands while the pass synchronizes its pipe with the
    // history waits for that: darktable's dt_dev_pixelpipe_synch_all, about
    // 9 ms here, which each draft after a new history item pays itself
    // too. otherwise the draft is about as quick as with no pass beside it.
    // under F52's pass, which held the render lock, it waited up to 200 ms
    #expect(worst.draft - typical < 20, "an edit \(worst.after) ms into the pass: draft \(worst.draft) ms, alone \(typical) ms")
  }
}
