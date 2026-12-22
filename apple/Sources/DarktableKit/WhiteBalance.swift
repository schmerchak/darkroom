import CDTEngine
import Foundation

/// white balance (temperature.c) as a temperature and a tint, for one
/// image: its params store per-channel multipliers, and a mode in `preset`.
/// the conversions are darktable's (dte_white_balance.c), through the
/// camera's matrix; this decides what to store for each choice, and which
/// choice stored multipliers stand for, as temperature.c gui_update()
/// labels them
public struct WhiteBalance: Sendable, Equatable {
  /// the camera's multipliers, green 1
  public let asShot: [Double]
  /// darktable's camera reference: the multipliers for D65 daylight
  public let daylight: [Double]
  /// the conversions mean something: there is a matrix for the camera
  public let convertible: Bool
  /// the camera's presets, by name, in darktable's order
  public let presets: [CameraPreset]
  let xyzToCam: [Double]
  let camToXyz: [Double]

  /// temperature.c DT_IOP_LOWEST_TEMPERATURE and the others
  public static let temperatures = 1901.0...25000.0
  public static let tints = 0.135...2.326

  /// darktable's neutral tint: the light on the blackbody or daylight
  /// locus
  public static let neutralTint = 1.0

  // tint as Lightroom shows it: 0 at neutral, magenta positive (right),
  // green negative (left). darktable's tint divides the light's Y by the
  // multiplier at constant X and Z (temperature.c
  // _temperature_tint_to_XYZ), which moves its chromaticity along a
  // straight line in CIE 1960 uv, the space correlated color temperature
  // and Adobe's tint are measured in. the scale is the signed distance
  // along that line from neutral, for the D65 reference light, times 3000
  // (Adobe's tint units: 150 is 0.05 uv). equal values either way move the
  // light equally far; a log of the multiplier would not (halving it moves
  // the light 0.095 uv, doubling it 0.139). darktable's limits land at
  // -521 and +541. fixed, not per temperature, so a tint keeps its number
  // while the temperature moves, and the inverse is exact
  private static let referenceX = 0.95047, referenceZ = 1.08883
  // uv distance per unit change of 1/(X + 15Y + 3Z)
  private static let uvPerStep = (16 * referenceX * referenceX
                                  + 0.16 * pow(referenceX + 3 * referenceZ, 2)).squareRoot()
  private static let tintUnitsPerUV = 3000.0
  private static func denominator(_ tint: Double) -> Double {
    referenceX + 15 / tint + 3 * referenceZ
  }

  /// darktable's tint multiplier on the signed scale
  public static func signedTint(_ tint: Double) -> Double {
    guard tint != neutralTint else { return 0 }
    let step = 1 / denominator(tint) - 1 / denominator(neutralTint)
    return -tintUnitsPerUV * uvPerStep * step
  }

  /// the multiplier for a value on the signed scale
  public static func tint(signed: Double) -> Double {
    guard signed != 0 else { return neutralTint }
    let d = 1 / (1 / denominator(neutralTint) - signed / (tintUnitsPerUV * uvPerStep))
    return 15 / (d - referenceX - 3 * referenceZ)
  }

  /// the tint slider's everyday span: Lightroom's
  public static let signedTintSlider = -150.0...150.0
  /// what can be typed: darktable's limits
  public static var signedTintLimits: ClosedRange<Double> {
    signedTint(tints.upperBound)...signedTint(tints.lowerBound)
  }
  /// a tenth of a unit is finer than darktable's three decimals of tint
  public static func signedTintFormat(locale: Locale = .autoupdatingCurrent) -> ValueFormat {
    ValueFormat(fractionLength: 1, plusSign: true, locale: locale)
  }

  /// the values of temperature's `preset` param (temperature.c
  /// DT_IOP_TEMP_*): camera presets follow at their menu positions
  public enum Stored {
    public static let unknown = -1
    public static let asShot = 0
    public static let spot = 1
    public static let user = 2
    public static let daylight = 3
  }

  /// the preset a stored value names: as shot before the module is read,
  /// and unknown for NaN or an infinity, which the multipliers then name,
  /// as for a legacy edit
  public static func preset(_ stored: Double?) -> Int {
    guard let stored else { return Stored.asShot }
    return stored.integer() ?? Stored.unknown
  }

  /// what the white balance is set to, as its menu offers it
  public enum Mode: Hashable, Sendable {
    case asShot
    /// darktable's "camera reference": D65, which color calibration then
    /// adapts from
    case daylight
    /// set by temperature and tint, the multipliers, or an area picked
    case custom
    /// a camera preset, by menu position, at a fine-tuning
    case camera(position: Int, tuning: Int)
  }

  public struct CameraPreset: Sendable, Equatable, Identifiable {
    public let position: Int
    public let name: String
    /// in increasing order
    public let tunings: [Tuning]
    public var id: Int { position }

    public struct Tuning: Sendable, Equatable {
      public let tuning: Int
      public let coefficients: [Double]
    }

    /// fine-tuning applies: the preset lists more than one
    public var tunable: Bool { tunings.count > 1 }
    public var tuningRange: ClosedRange<Int> { (tunings.first?.tuning ?? 0)...(tunings.last?.tuning ?? 0) }
    /// the tuning a pick starts at: 0, as darktable's fine-tune slider
    /// resets to, or the nearest listed
    public var neutralTuning: Int { tuningRange.contains(0) ? 0 : (tunings.first?.tuning ?? 0) }

    /// the multipliers at a tuning: listed, or between two listed ones
    /// (temperature.c _preset_tune_callback, dt_wb_preset_interpolate)
    public func coefficients(tuning: Int) -> [Double]? {
      if let exact = tunings.first(where: { $0.tuning == tuning }) { return exact.coefficients }
      guard let upper = tunings.firstIndex(where: { $0.tuning > tuning }), upper > 0 else { return nil }
      let a = tunings[upper - 1], b = tunings[upper]
      let t = Double(tuning - a.tuning) / Double(b.tuning - a.tuning)
      // the fourth channel is not interpolated: darktable leaves it 0
      return (0..<3).map { 1 / ((1 - t) / a.coefficients[$0] + t / b.coefficients[$0]) } + [0]
    }
  }

  public init(asShot: [Double], daylight: [Double], convertible: Bool, presets: [CameraPreset],
              xyzToCam: [Double], camToXyz: [Double]) {
    self.asShot = asShot
    self.daylight = daylight
    self.convertible = convertible
    self.presets = presets
    self.xyzToCam = xyzToCam
    self.camToXyz = camToXyz
  }

  /// the multipliers, green 1, for light of a temperature (kelvin) and
  /// tint (darktable's: 1 neutral, lower magenta, higher green). the
  /// fourth is not finite for a three-color sensor
  public func coefficients(temperature: Double, tint: Double) -> [Double] {
    var out = [Double](repeating: 0, count: 4)
    xyzToCam.withUnsafeBufferPointer { dte_wb_coefficients($0.baseAddress, temperature, tint, &out) }
    return out
  }

  /// the temperature and tint of multipliers. exact is false where they
  /// lie outside darktable's range, which the result is clamped to
  public func temperature(of coefficients: [Double]) -> (temperature: Double, tint: Double, exact: Bool) {
    var t = 0.0, tint = 0.0
    let c = (coefficients + [0, 0, 0, 0]).prefix(4).map { $0 }
    let status = camToXyz.withUnsafeBufferPointer { dte_wb_temperature($0.baseAddress, c, &t, &tint) }
    return (t, tint, status == 0)
  }

  /// the multipliers processing applies for stored params: as shot and
  /// camera reference apply the image's own, whatever is stored
  /// (temperature.c _own_coeffs, _params_mode)
  public func applied(preset: Int, stored: [Double]) -> [Double] {
    switch preset {
    case Stored.asShot: asShot
    case Stored.daylight: daylight
    case Stored.unknown where Self.equalChroma(stored, asShot): asShot
    case Stored.unknown where Self.equalChroma(stored, daylight): daylight
    default: stored
    }
  }

  /// the choice stored params stand for, as temperature.c gui_update()
  /// labels them: a legacy edit (no mode) by its multipliers, a camera
  /// preset by its tunings, the saved one first; anything else is custom
  public func mode(preset: Int, stored: [Double]) -> Mode {
    switch preset {
    case Stored.asShot: return .asShot
    case Stored.daylight: return .daylight
    case Stored.unknown where Self.equalChroma(stored, asShot): return .asShot
    case Stored.unknown where Self.equalChroma(stored, daylight): return .daylight
    case Stored.unknown, 4...:
      let saved = presets.filter { $0.position == preset }
      for candidate in saved + presets {
        for tuning in candidate.tuningRange {
          if let c = candidate.coefficients(tuning: tuning), Self.equalChroma(stored, c) {
            return .camera(position: candidate.position, tuning: tuning)
          }
        }
      }
      return .custom
    default: return .custom
    }
  }

  /// what to store for a choice: the `preset` param and the multipliers,
  /// as temperature.c _preset_tune_callback() sets them. custom keeps
  /// `custom`, the multipliers last set by hand. nil for a camera preset
  /// this image does not have
  public func values(for mode: Mode, custom: [Double]) -> [String: Double]? {
    let (preset, coefficients): (Int, [Double])
    switch mode {
    case .asShot: (preset, coefficients) = (Stored.asShot, asShot)
    case .daylight: (preset, coefficients) = (Stored.daylight, daylight)
    case .custom: (preset, coefficients) = (Stored.user, custom)
    case .camera(let position, let tuning):
      guard let c = presets.first(where: { $0.position == position })?.coefficients(tuning: tuning) else {
        return nil
      }
      (preset, coefficients) = (position, c)
    }
    return Self.values(preset: preset, coefficients)
  }

  /// the multipliers for a temperature and tint, stored as set by hand
  /// (temperature.c _temp_tint_callback)
  public func values(temperature: Double, tint: Double) -> [String: Double] {
    Self.values(preset: Stored.user, coefficients(temperature: temperature, tint: tint))
  }

  /// multipliers params can hold (temperature.c: 0 to 8). at the far ends
  /// of temperature and tint, light the camera's matrix maps outside its
  /// gamut gives a negative or huge multiplier, which would be clamped
  public static func storable(_ coefficients: [Double]) -> Bool {
    coefficients.prefix(3).allSatisfy { $0 > 0 && $0 <= 8 }
  }

  /// the param names of the multipliers, in channel order
  public static let channels = ["red", "green", "blue", "various"]

  /// params for a preset and multipliers. a fourth multiplier that is not
  /// finite, as darktable computes one for a three-color sensor, is not
  /// stored: no such sensor reads it
  public static func values(preset: Int, _ coefficients: [Double]) -> [String: Double] {
    var values = ["preset": Double(preset)]
    for (name, c) in zip(channels, coefficients) where c.isFinite { values[name] = c }
    return values
  }

  /// develop.c dt_dev_equal_chroma(): the first three channels, as floats
  static func equalChroma(_ a: [Double], _ b: [Double]) -> Bool {
    guard a.count >= 3, b.count >= 3 else { return false }
    return (0..<3).allSatisfy { abs(Float(a[$0]) - Float(b[$0])) < 0.00001 }
  }
}

extension WhiteBalance: Decodable {
  private enum Keys: String, CodingKey {
    case asShot = "as_shot", daylight, matrix, presets
    case xyzToCam = "xyz_to_cam", camToXyz = "cam_to_xyz"
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    // null for a multiplier that is not finite
    func multipliers(_ key: Keys) throws -> [Double] { try c.decode([Double?].self, forKey: key).map { $0 ?? .infinity } }
    self.init(asShot: try multipliers(.asShot),
              daylight: try multipliers(.daylight),
              convertible: try c.decode(Bool.self, forKey: .matrix),
              presets: try c.decode([CameraPreset].self, forKey: .presets),
              xyzToCam: try c.decode([Double].self, forKey: .xyzToCam),
              camToXyz: try c.decode([Double].self, forKey: .camToXyz))
  }
}

extension WhiteBalance.CameraPreset: Decodable {
  private enum Keys: String, CodingKey { case position, name, tunings }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    position = try c.decode(Int.self, forKey: .position)
    name = try c.decode(String.self, forKey: .name)
    tunings = try c.decode([Tuning].self, forKey: .tunings)
  }
}

extension WhiteBalance.CameraPreset.Tuning: Decodable {
  private enum Keys: String, CodingKey { case tuning, coeffs }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    tuning = try c.decode(Int.self, forKey: .tuning)
    coefficients = try c.decode([Double?].self, forKey: .coeffs).map { $0 ?? .infinity }
  }
}
