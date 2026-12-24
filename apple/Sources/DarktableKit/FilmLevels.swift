import CDTEngine
import Foundation

/// the lightest and darkest tone a paper gives, or a film scanned, in
/// linear luminance, 1 being display white (dte_spektrafilm_tones_json)
public struct StockTones: Sendable, Hashable {
  public let light: Double
  public let dark: Double

  public init(light: Double, dark: Double) {
    self.light = light
    self.dark = dark
  }

  /// Double-X on 2302, until the pack's own are read
  public static let typical = StockTones(light: 0.749, dark: 0.0028)

  /// CIE lightness, 0...1, which tone curve's axes are in
  public static func lightness(_ y: Double) -> Double {
    (y > 216.0 / 24389 ? 116 * cbrt(y) - 16 : y * 24389 / 27) / 100
  }
}

extension SpektrafilmPack {
  /// the tones an edit's print can have: its paper's, or its film's while
  /// that is scanned, with the module's own output gains
  /// (spektrafilm.c:297, :305)
  public func tones(_ values: [String: Double]) -> StockTones {
    let stock = (values["scan_film"] ?? 0) != 0 ? film(values) : paper(values)
    let own = stock.flatMap { tones[$0.hash] } ?? .typical
    let gain = (values["output_luminance_boost"] ?? 1) * (values["output_scale"] ?? 1)
    return StockTones(light: own.light * gain, dark: own.dark * gain)
  }
}

extension Engine {
  /// each stock's tones by its hash, from the pack spektrafilmPack() reads.
  /// it simulates every stock, some 200 ms: call it from a worker
  public func spektrafilmTones(pack: UInt32 = 0, table: UInt32 = 0, upsampling: UInt32 = 0) -> [UInt32: StockTones] {
    struct Row: Decodable { let hash: UInt32, light: Double, dark: Double }
    guard let json = dte_spektrafilm_tones_json(pack, table, upsampling) else { return [:] }
    defer { dte_free(json) }
    let rows = (try? JSONDecoder().decode([Row].self, from: Data(bytes: json, count: strlen(json)))) ?? []
    return Dictionary(rows.map { ($0.hash, StockTones(light: $0.light, dark: $0.dark)) }) { a, _ in a }
  }
}

/// Adjust's Whites and Blacks with film on. a print's white is its
/// paper's, some 30 levels under the display's, and spektrafilm has no
/// setting that brings it there. so the two are the ends of a tone curve
/// after film (tonecurve.c; pipe order 48, film 46.7): an instance of our
/// own, found by its name, so that a curve the user drew is never touched.
/// on the curve's default "RGB, linked channels" with "average RGB", hue
/// and saturation stay exactly as they were, and the shadows with them; rgb
/// levels, moved after film, darkened them (level 40 to 31, paper white at
/// display white).
///
/// positions run -1...1. Whites' "+" moves the curve's white in: halfway
/// the paper's white is display white, and beyond it highlights clip; "-"
/// lowers the display's end. Blacks mirrors it. a node at mid-gray keeps
/// the midtones
public enum FilmLevels {
  public static let op = "tonecurve"
  /// what marks the instance as ours. it shows in the module list
  public static let name = "film whites and blacks"

  public struct Positions: Sendable, Equatable {
    public var whites: Double
    public var blacks: Double

    public init(whites: Double = 0, blacks: Double = 0) {
      self.whites = whites
      self.blacks = blacks
    }

    public var isZero: Bool { whites == 0 && blacks == 0 }

    public subscript(_ control: Adjust.Control) -> Double {
      get { control == .whites ? whites : blacks }
      set { if control == .whites { whites = newValue } else { blacks = newValue } }
    }
  }

  /// our instance; nil until a slider first left 0
  public static func instance(in modules: [ModuleInfo]) -> ModuleInfo? {
    modules.last { $0.op == op && $0.multiNameHandEdited && $0.multiName == name }
  }

  private static let middle = 0.5
  /// how far past the paper's own tone, in lightness, a full slider reaches
  private static let beyond = 0.1
  /// the display's white and black at -1 and +1, in lightness
  private static let dimmest = 0.85, palest = 0.1

  private static func node(_ i: Int) -> (x: String, y: String) {
    ("tonecurve[0][\(i)].x", "tonecurve[0][\(i)].y")
  }
  private static let count = "tonecurve_nodes[0]"

  /// where the curve's white is with Whites halfway, and all the way
  private static func whiteStops(_ tones: StockTones) -> (half: Double, full: Double) {
    // a scanned negative's lightest tone may be near mid-gray, and an
    // output gain may take the paper's past display white already
    let half = min(max(StockTones.lightness(tones.light), 0.66), 0.98)
    return (half, max(half - beyond, 0.6))
  }

  private static func blackStops(_ tones: StockTones) -> (half: Double, full: Double) {
    let half = min(max(StockTones.lightness(tones.dark), 0.02), 0.25)
    return (half, half + beyond)
  }

  /// between 0, a stop at 0.5 and one at 1, each half linear
  private static func at(_ s: Double, _ zero: Double, _ stops: (half: Double, full: Double)) -> Double {
    s <= 0.5 ? zero + (stops.half - zero) * 2 * s : stops.half + (stops.full - stops.half) * (2 * s - 1)
  }

  private static func inverse(_ x: Double, _ zero: Double, _ stops: (half: Double, full: Double)) -> Double {
    let first = (x - zero) / (stops.half - zero)
    return min(max(first <= 1 ? first / 2 : (1 + (x - stops.half) / (stops.full - stops.half)) / 2, 0), 1)
  }

  private static func ends(_ p: Positions, _ tones: StockTones) -> (black: CurvePoint, white: CurvePoint) {
    let w = min(max(p.whites, -1), 1), b = min(max(p.blacks, -1), 1)
    return (CurvePoint(x: b < 0 ? at(-b, 0, blackStops(tones)) : 0, y: b > 0 ? palest * b : 0),
            CurvePoint(x: w > 0 ? at(w, 1, whiteStops(tones)) : 1, y: w < 0 ? 1 + (1 - dimmest) * w : 1))
  }

  /// the whole curve for `p`, as our instance starts
  public static func curve(_ p: Positions, tones: StockTones) -> [String: Double] {
    let (black, white) = ends(p, tones)
    var values: [String: Double] = [
      count: 3, "tonecurve_type[0]": Double(CurveInterpolation.monotonic.rawValue),
      // DT_S_SCALE_AUTOMATIC_RGB (tonecurve.c:102), DT_RGB_NORM_AVERAGE
      "tonecurve_autoscale_ab": 3, "preserve_colors": 3,
    ]
    for (i, p) in [black, CurvePoint(x: middle, y: middle), white].enumerated() {
      values[node(i).x] = p.x
      values[node(i).y] = p.y
    }
    return values
  }

  /// what moving to `p` sets: the first and last node, and nothing else,
  /// so that nodes added to our curve in the module stay; the whole curve
  /// if none is left between them, as after the module's reset. `values`
  /// are the module's now
  public static func setting(_ p: Positions, values: [String: Double], tones: StockTones) -> [String: Double] {
    let last = (values[count]?.integer() ?? 0) - 1
    guard last >= 2 else { return curve(p, tones: tones) }
    var (black, white) = ends(p, tones)
    black.x = min(black.x, (values[node(1).x] ?? 1) - Curve.minimumGap)
    white.x = max(white.x, (values[node(last - 1).x] ?? 0) + Curve.minimumGap)
    return [node(0).x: max(black.x, 0), node(0).y: black.y, node(last).x: min(white.x, 1), node(last).y: white.y]
  }

  /// the positions a curve is at, from its first and last node
  public static func positions(_ values: [String: Double], tones: StockTones) -> Positions {
    let last = (values[count]?.integer() ?? 0) - 1
    guard last >= 1, let bx = values[node(0).x], let by = values[node(0).y],
          let wx = values[node(last).x], let wy = values[node(last).y] else { return Positions() }
    return Positions(
      whites: wx < 1 ? inverse(wx, 1, whiteStops(tones)) : wy < 1 ? -min((1 - wy) / (1 - dimmest), 1) : 0,
      blacks: bx > 0 ? -inverse(bx, 0, blackStops(tones)) : by > 0 ? min(by / palest, 1) : 0)
  }
}
