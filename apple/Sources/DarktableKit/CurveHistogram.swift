import Foundation

/// a curve module's input histogram, as darktable collects it for the
/// module's graph: 256 bins of four channels, the module's input binned
/// in its own space over the curve's x axis (rgb curve: working RGB per
/// channel, middle gray at the center when it compensates; tone curve:
/// Lab, L 0-100, a and b -128-128). the engine collects it on
/// full-resolution passes only (dte_session_histogram)
public struct CurveHistogram: Sendable, Equatable {
  public static let binCount = 256
  /// counts, four per bin (the fourth unused)
  public let bins: [UInt32]

  public init(bins: [UInt32]) {
    precondition(bins.count == 4 * Self.binCount)
    self.bins = bins
  }

  /// the height of each bin, 0-1, for the mean of `channels`, scaled as
  /// darktable's curve graphs draw theirs (rgbcurve.c:889-930,
  /// tonecurve.c:1507-1540): to the tallest bin, on a logarithmic scale
  /// by default (the histogram's default, darktableconfig.xml.in,
  /// plugins/darkroom/histogram/histogram), log(1 + n) / log(1 + max).
  /// the tallest leaves out the first bin, the clipped blacks, as
  /// histogram.c's _histogram_max does; it is cut off at the top
  public func heights(of channels: [Int], logarithmic: Bool = true) -> [Double] {
    guard !channels.isEmpty else { return [Double](repeating: 0, count: Self.binCount) }
    let counts = (0..<Self.binCount).map { k in
      channels.reduce(0.0) { $0 + Double(bins[4 * k + $1]) } / Double(channels.count)
    }
    let top = counts.dropFirst().max() ?? 0
    guard top > 0 else { return [Double](repeating: 0, count: Self.binCount) }
    let scale = logarithmic ? log1p(top) : top
    return counts.map { min(1, (logarithmic ? log1p($0) : $0) / scale) }
  }
}

/// what a curve graph shows of the histogram, and in which color
public struct CurveHistogramShape: Sendable, Equatable {
  public enum Tint: Sendable, Equatable { case neutral, red, green, blue }
  /// the histogram's channels, drawn as their mean
  public let channels: [Int]
  public let tint: Tint

  public init(channels: [Int], tint: Tint) {
    self.channels = channels
    self.tint = tint
  }
}

extension CurveLayout {
  /// the histogram behind `channel`'s curve. rgb curve's linked curve
  /// applies to R, G and B alike: darktable draws the three in their
  /// colors added together (rgbcurve.c:909-919); here their mean, in gray,
  /// as one shape for one curve. with independent channels, the edited
  /// channel's in its color (rgbcurve.c:921-927). tone curve's channels
  /// are L, a and b, drawn in darktable's one histogram color
  /// (tonecurve.c:1529); in its linked modes, RGB and XYZ included, the
  /// curve is L's and so is the histogram, as darktable draws it whatever
  /// "preserve colors" says
  public func histogram(channel: Int, independent: Bool) -> CurveHistogramShape {
    guard op == "rgbcurve" else { return CurveHistogramShape(channels: [channel], tint: .neutral) }
    guard independent else { return CurveHistogramShape(channels: [0, 1, 2], tint: .neutral) }
    let tints: [CurveHistogramShape.Tint] = [.red, .green, .blue]
    return CurveHistogramShape(channels: [channel], tint: tints[min(channel, 2)])
  }
}

extension CurveHistogramShape.Tint {
  /// how far the fill stands off the graph's background: soft enough for
  /// the curve and grid drawn over it to lead, plain enough to read as a
  /// shape. WCAG's 3:1 is for what must be seen to use a control; the
  /// curve and its points have it, this is a backdrop to them
  public static let contrast = 1.5

  /// the fill's color, before its opacity: the channel's own hue. a
  /// primary as it is cannot stand off every panel (pure green on the
  /// light panel reaches 1.1:1 at most, pure blue on the dark one 1.2:1),
  /// so the light appearance takes a deeper shade of it and the dark one a
  /// paler, of the same hue
  public func color(dark: Bool) -> Contrast.RGB {
    switch (self, dark) {
    case (.neutral, false): Contrast.RGB(white: 0)
    case (.neutral, true): Contrast.RGB(white: 1)
    case (.red, false): Contrast.RGB(0.85, 0, 0)
    case (.red, true): Contrast.RGB(1, 0.35, 0.35)
    case (.green, false): Contrast.RGB(0, 0.5, 0)
    case (.green, true): Contrast.RGB(0.35, 1, 0.35)
    case (.blue, false): Contrast.RGB(0, 0, 1)
    case (.blue, true): Contrast.RGB(0.45, 0.55, 1)
    }
  }

  /// the least opacity at which color(dark:) reaches `contrast` over
  /// `background`
  public func alpha(over background: Contrast.RGB, dark: Bool) -> Double {
    Contrast.alpha(reaching: Self.contrast, color: color(dark: dark), over: background) ?? 1
  }
}
