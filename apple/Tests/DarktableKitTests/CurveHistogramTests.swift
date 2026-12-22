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
    _ = try #require(session.render())
    #expect(session.histogram(op: "rgbcurve") == nil)

    #expect(session.setEnabled(op: "rgbcurve", true))
    let before = session.histogramSerial
    _ = try #require(session.render())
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
    _ = try #require(session.render())
    let start = try #require(session.histogram(op: "rgbcurve"))
    let serial = session.histogramSerial

    // a curve point dragged: the full pass after it bins the same input
    #expect(session.set(op: "rgbcurve", field: "curve_nodes[0][1].y", value: 0.8))
    _ = try #require(session.render())
    #expect(session.histogram(op: "rgbcurve") == start)
    #expect(session.histogramSerial == serial)

    // exposure raised on a draft: the curve's input moved, but drafts
    // collect nothing
    let ev = try #require(session.get(op: "exposure", field: "exposure"))
    session.setDraft(0.25)
    #expect(session.set(op: "exposure", field: "exposure", value: ev + 2))
    _ = try #require(session.render())
    #expect(session.histogram(op: "rgbcurve") == start)
    #expect(session.histogramSerial == serial)

    // the settled pass brings it: two stops brighter, it moves up
    session.setDraft(1)
    _ = try #require(session.render())
    let brighter = try #require(session.histogram(op: "rgbcurve"))
    #expect(session.histogramSerial != serial)
    #expect(mean(normalized(brighter, 1)) > mean(normalized(start, 1)) + 10)
  }

  @Test func compensatedMiddleGrayMovesTheBinsAsTheAxis() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 600, height: 400)
    #expect(session.setEnabled(op: "rgbcurve", true))
    _ = try #require(session.render())
    let linear = try #require(session.histogram(op: "rgbcurve"))
    #expect(session.set(op: "rgbcurve", field: "compensate_middle_grey", value: 1))
    _ = try #require(session.render())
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
    _ = try #require(session.render())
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
    _ = try #require(session.render())
    #expect(session.histogram(op: "tonecurve") == nil)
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
