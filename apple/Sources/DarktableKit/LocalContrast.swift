import Foundation

/// how a numeric setting is presented when darktable shows it otherwise
/// than its parameter's description says: another name, a narrower range,
/// a percentage. the value itself stays the parameter's
public struct FieldDisplay: Sendable, Equatable {
  public let label: String
  /// what the slider covers, in the parameter's own units
  public let range: ClosedRange<Double>
  /// what a reset to default puts back, in the parameter's units; nil
  /// for the parameter's own default
  public let defaultValue: Double?
  /// shown = stored * scale + offset
  public let scale: Double
  public let offset: Double
  /// after the number: "%", or nothing
  public let unit: String
  /// decimals of the shown number
  public let fractionLength: Int
  /// what the setting does, for its help tag
  public let help: String?

  public init(label: String, range: ClosedRange<Double>, defaultValue: Double? = nil, scale: Double = 1,
              offset: Double = 0, unit: String = "", fractionLength: Int = 2, help: String? = nil) {
    self.label = label
    self.range = range
    self.defaultValue = defaultValue
    self.scale = scale
    self.offset = offset
    self.unit = unit
    self.fractionLength = fractionLength
    self.help = help
  }

  func with(fractionLength: Int) -> FieldDisplay {
    FieldDisplay(label: label, range: range, defaultValue: defaultValue, scale: scale, offset: offset, unit: unit,
                 fractionLength: fractionLength, help: help)
  }

  public func shown(_ stored: Double) -> Double { stored * scale + offset }
  public func stored(_ shown: Double) -> Double { (shown - offset) / scale }
}

/// local contrast (bilat.c). its two filters read sigma_r and sigma_s as
/// different settings: highlights and shadows for the local laplacian,
/// contrast (range sigma) and coarseness (spatial sigma) for the bilateral
/// grid. darktable gives each mode sliders of its own on the same two
/// parameters, and a mode switch copies the new mode's sliders into them
/// (gui_changed, bilat.c:380-391). a stored 0.5 is 50% highlights, but a
/// contrast of 0.5 is a fraction of the bilateral grid's 1-100 range
public enum LocalContrast {
  public static let op = "bilat"
  /// dt_iop_bilat_mode_t
  public static let bilateral = 0.0, laplacian = 1.0

  /// how darktable shows a setting in a mode (bilat.c gui_init, 429-480):
  /// "%" multiplies by 100 (bauhaus.c dt_bauhaus_slider_set_format), and
  /// detail is offset by 100, so -1 is 0%
  public static func display(of field: String, mode: Double) -> FieldDisplay? {
    let isLaplacian = mode == laplacian
    switch field {
    case "detail":
      return FieldDisplay(label: "Detail", range: -1...4, scale: 100, offset: 100, unit: "%", fractionLength: 0,
                          help: "Changes the local contrast")
    case "sigma_r" where isLaplacian:
      return FieldDisplay(label: "Highlights", range: 0...2, defaultValue: 0.5, scale: 100, unit: "%",
                          fractionLength: 0, help: "Changes the local contrast of highlights")
    case "sigma_s" where isLaplacian:
      return FieldDisplay(label: "Shadows", range: 0...2, defaultValue: 0.5, scale: 100, unit: "%",
                          fractionLength: 0, help: "Changes the local contrast of shadows")
    case "sigma_r":
      return FieldDisplay(label: "Contrast", range: 1...100, defaultValue: 20, fractionLength: 0,
                          help: "The lightness difference that counts as an edge (range sigma of the bilateral filter)")
    case "sigma_s":
      return FieldDisplay(label: "Coarseness", range: 3...100, defaultValue: 50, fractionLength: 0,
                          help: "The size of the local details (spatial sigma of the bilateral filter)")
    case "midtone":
      return FieldDisplay(label: "Midtone range", range: 0.001...1, fractionLength: 3,
                          help: "What counts as midtones. Lower it to compress the dynamic range, raise it for stronger local contrast")
    default:
      return nil
    }
  }

  /// each mode's sigma_r and sigma_s as they were when it was left, as
  /// darktable's hidden sliders keep them until gui_update sets them back
  /// to their defaults
  public struct Memory: Sendable, Equatable {
    var values: [Double: [String: Double]] = [:]
    public init() {}
  }

  static let shared = ["sigma_r", "sigma_s"]

  /// the values to set, the mode with them, to switch to `mode` from
  /// `values`: the new mode's from when it was left, or its defaults. empty
  /// if it is the current mode. detail and midtone range carry over
  public static func switching(to mode: Double, from values: [String: Double],
                               memory: inout Memory) -> [String: Double] {
    let current = values["mode"] ?? laplacian
    guard mode != current else { return [:] }
    memory.values[current] = values.filter { shared.contains($0.key) }
    var out = ["mode": mode]
    for name in shared {
      out[name] = memory.values[mode]?[name] ?? display(of: name, mode: mode)?.defaultValue
    }
    return out
  }
}
