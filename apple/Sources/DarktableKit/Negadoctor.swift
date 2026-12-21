import Foundation

/// negadoctor (negative doctor) turns a scan of a film negative into a
/// positive. its film base and white balance are per-channel arrays,
/// which the inspector sets with controls of its own. what darktable's
/// color pickers compute from an area of the image (negadoctor.c:716-889)
/// is computed here from the module's input, which the engine renders
public enum Negadoctor {
  /// the film_stock param (negadoctor.c:62-67)
  public enum Stock: Int, Sendable {
    case blackAndWhite = 0
    case color = 1
  }

  /// the film base's channels that apply: black-and-white film reads the
  /// first for all three (commit_params(), negadoctor.c:250-254), and
  /// darktable hides the others for it (toggle_stock_controls(),
  /// negadoctor.c:458-482)
  public static func filmBaseChannels(_ stock: Stock) -> [Int] {
    stock == .blackAndWhite ? [0] : [0, 1, 2]
  }

  /// the darkest level negadoctor reads, -32 EV (negadoctor.c:56)
  static let threshold = 2.3283064365386963e-10

  /// the film base: its color in the scan, where the film is clearest.
  /// on a negative that is the brightest part of the scan: the rebate
  /// between frames, or else the thinnest shadows, which are close to it.
  /// what is brighter still is light that missed the film (sprocket holes,
  /// the light past its edge), at least half a stop brighter than the
  /// base: even a clear black-and-white base has a density of about 0.2.
  /// such a jump in the brightest 10% is cut off with what is above it;
  /// of the rest, the brightest 0.5% is left out (blurred hole edges,
  /// scratches) and the next 1.5% averaged. nil for an image with no
  /// usable pixels
  public static func filmBase(in image: PixelBuffer) -> [Double]? {
    let px = image.pixels
    var levels: [(level: Float, index: Int)] = []
    levels.reserveCapacity(px.count / 4)
    for i in stride(from: 0, to: px.count, by: 4) {
      let r = px[i], g = px[i + 1], b = px[i + 2]
      guard r.isFinite, g.isFinite, b.isFinite else { continue }
      let level = (r + g + b) / 3
      if level > 0 { levels.append((level, i)) }
    }
    guard levels.count >= 1000 else { return nil }
    levels.sort { $0.level < $1.level }
    let film = levels.count - lightPixels(levels.map(\.level))
    let top = film - 1 - film / 200
    let bottom = film - film / 50
    guard bottom <= top else { return nil }
    var sum = [0.0, 0.0, 0.0]
    for k in bottom...top {
      let i = levels[k].index
      for c in 0..<3 { sum[c] += Double(px[i + c]) }
    }
    let base = sum.map { $0 / Double(top - bottom + 1) }
    return base.allSatisfy({ $0 > threshold }) ? base : nil
  }

  /// how many of the brightest pixels are light that missed the film: those
  /// above the first jump of half a stop or more over 0.5% of the pixels,
  /// looking down from the top through the brightest 10%. levels sorted,
  /// darkest first
  static func lightPixels(_ levels: [Float]) -> Int {
    let n = levels.count
    let window = max(1, n / 200)
    var k = n - 1
    while k - window >= n - n / 10 {
      // everything above the window's lower end: a few pixels of the
      // base may go with it, of a cluster much larger
      if log2(levels[k] / levels[k - window]) >= 0.5 { return n - 1 - (k - window) }
      k -= window
    }
    return 0
  }

  /// what sampling the film base sets: every channel to the sample, as
  /// darktable's picker does (apply_auto_Dmin(), negadoctor.c:716-726).
  /// black-and-white film reads the first only (commit_params(),
  /// negadoctor.c:250-254); the others keep the base's color for a switch
  /// to color film
  public static func sampledFilmBase(_ base: [Double]) -> [String: Double] {
    ["Dmin[0]": base[0], "Dmin[1]": base[1], "Dmin[2]": base[2]].mapValues { min(max($0, 0.00001), 1.5) }
  }

  /// the film base each channel is read against, as commit_params() uses
  /// it (negadoctor.c:250-254)
  static func filmBase(_ values: [String: Double]) -> [Double] {
    let stock = Stock(rawValue: Int(values["film_stock"] ?? 1)) ?? .color
    let dmin = (0..<3).map { values["Dmin[\($0)]"] ?? 1 }
    return stock == .blackAndWhite ? Array(repeating: dmin[0], count: 3) : dmin
  }

  /// the darkest and brightest of the picture, per channel, as darktable's
  /// picker reports them for an area (picked_color_min, picked_color_max),
  /// from the pixels no clearer than the film base: the light that missed
  /// the film is left out. the extremes are taken at 0.1% from either end,
  /// as a picker's single pixels are noise
  static func range(in image: PixelBuffer, base: [Double]) -> (min: [Double], max: [Double])? {
    let px = image.pixels
    let limit = base.map { Float($0 * 1.02) }
    var channels: [[Float]] = [[], [], []]
    for i in stride(from: 0, to: px.count, by: 4) {
      let rgb = [px[i], px[i + 1], px[i + 2]]
      guard rgb.allSatisfy({ $0.isFinite }), (0..<3).allSatisfy({ rgb[$0] <= limit[$0] }) else { continue }
      for c in 0..<3 { channels[c].append(rgb[c]) }
    }
    guard channels[0].count >= 100 else { return nil }
    let sorted = channels.map { $0.sorted() }
    let n = sorted[0].count
    return (sorted.map { Double($0[n / 1000]) }, sorted.map { Double($0[n - 1 - n / 1000]) })
  }

  /// the print settings darktable's pickers compute from the picture, one
  /// after the other in the order of its interface: the film's density
  /// range, the scan's exposure bias, the paper black and the print
  /// exposure (apply_auto_Dmax(), apply_auto_offset(), apply_auto_black(),
  /// apply_auto_exposure(): negadoctor.c:731-888). darktable picks the
  /// extremes from an area; here they are the whole picture's, the light
  /// that missed the film left out. values are the module's current ones,
  /// the film base included.
  ///
  /// black-and-white film reads one film base for all channels, so a scan
  /// with a color cast (the light's, the base's own tint) stays tinted
  /// after inversion. on a black-and-white negative that cast is the same
  /// on every pixel: a constant per channel in density, which the shadows
  /// offsets (wb_low, times the exposure bias) take out exactly. they are
  /// set for it, measured on the base, with the bias moved as far as the
  /// offsets' range needs; the paper black and print exposure then fit
  /// the print to the moved bias
  public static func autoPrint(in image: PixelBuffer, _ values: [String: Double]) -> [String: Double] {
    let stock = Stock(rawValue: Int(values["film_stock"] ?? 1)) ?? .color
    let dmin = filmBase(values)
    guard let base = filmBase(in: image), let range = range(in: image, base: base) else { return [:] }
    let wbHigh = (0..<3).map { values["wb_high[\($0)]"] ?? 1 }
    var wbLow = (0..<3).map { values["wb_low[\($0)]"] ?? 1 }
    // the cast, in density: 0 where each channel has its own base
    let cast = (0..<3).map { stock == .blackAndWhite ? log10(base[$0] / dmin[$0]) : 0 }
    // density over the base, the cast taken out
    func density(_ c: Int, _ level: Double) -> Double { log10(dmin[c] / max(level, threshold)) + cast[c] }

    // white: the densest part
    let dMax = clamp((0..<3).map { density($0, range.min[$0]) }.max()!, 0.1, 6)
    // black: the clearest
    var offset = clamp((0..<3).map { density($0, range.max[$0]) / dMax }.min()!, -1, 1)
    if stock == .blackAndWhite, let neutral = neutralOffsets(cast: cast.map { $0 / dMax }, bias: offset) {
      offset = neutral.bias
      wbLow = neutral.wbLow
    }
    // the inversion, as process() computes it from commit_params()'s
    // values (negadoctor.c:241-249, 280-310)
    func corrected(_ c: Int, _ level: Double) -> Double {
      wbHigh[c] * (-log10(dmin[c] / max(level, threshold)) / dMax + offset * wbLow[c])
    }
    let black = clamp((0..<3).map { 0.1 - (1 - pow(10, corrected($0, range.max[$0]))) }.max()!, -0.5, 0.5)
    // darktable's own picker leaves wb_high out of the bias here
    // (negadoctor.c:874), which process() does not: the same while it is 1
    let exposure = clamp((0..<3).map { 0.96 / (1 - pow(10, corrected($0, range.min[$0])) + black) }.min()!,
                         0.5, 2)
    var result = ["D_max": dMax, "offset": offset, "black": black, "exposure": exposure]
    if stock == .blackAndWhite {
      for c in 0..<3 { result["wb_low[\(c)]"] = wbLow[c] }
    }
    return result
  }

  /// the exposure bias and shadows offsets that add the same to every
  /// channel's corrected density once its cast is out: bias × wbLow[c] =
  /// k - cast[c] for one k, as near the neutral bias as wb_low's range,
  /// 0.25 to 2, allows. the cast is in units of D_max. nil if there is
  /// none to take out
  static func neutralOffsets(cast: [Double], bias: Double) -> (bias: Double, wbLow: [Double])? {
    let lo = cast.min()!, hi = cast.max()!
    guard hi - lo > 1e-4 else { return nil }
    // every term the same sign, the largest at most 8 times the smallest
    // (2 / 0.25): k at least the spread / 7 past the cast on one side.
    // whichever side is nearer the neutral bias, which k replaces: the
    // paper black and exposure then fit the print to it
    let below = min(bias, lo - (hi - lo) / 7 * 1.05)
    let above = max(bias, hi + (hi - lo) / 7 * 1.05)
    let k = abs(below - bias) <= abs(above - bias) ? below : above
    let terms = cast.map { k - $0 }
    let size = terms.map(abs)
    // the bias as near k as the range allows, so a small cast keeps the
    // offsets near 1
    let magnitude = clamp(abs(k), size.max()! / 2, size.min()! / 0.25)
    let signed = k < 0 || (k == 0 && terms[0] < 0) ? -magnitude : magnitude
    guard abs(signed) <= 1 else { return nil }
    return (signed, terms.map { clamp($0 / signed, 0.25, 2) })
  }

  private static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }
}
