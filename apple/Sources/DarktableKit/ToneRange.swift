import Foundation

/// a tone mapper's scene range, and what darktable keeps in step with it
/// when one end moves (each module's gui_changed): what the module's rows
/// and Adjust's Whites and Blacks set together, as one edit
public enum ToneRange {
  /// the settings an edit of `field` of `op` to `value` sets: the field,
  /// and those darktable moves with it. nil when it moves alone.
  /// `values` are the module's settings before the edit
  public static func moving(_ field: String, of op: String, to value: Double,
                            values: [String: Double]) -> [String: Double]? {
    switch (op, field) {
    // filmicrgb.c:4640-4674: with auto hardness on, a new white or black
    // recomputes the hardness that maps middle gray to its target
    case ("filmicrgb", "white_point_source"), ("filmicrgb", "black_point_source"):
      guard (values["auto_hardness"] ?? 0) != 0, let target = values["grey_point_target"],
            var black = values["black_point_source"], var white = values["white_point_source"] else { return nil }
      if field == "white_point_source" { white = value } else { black = value }
      // _compute_output_power, filmicrgb.c:2591-2601, within the
      // parameter's 1...10 (filmicrgb.c:181)
      // the parameters' limits keep black below 0 below white; a value
      // past them, which no slider sets, would make no hardness
      guard black < 0, white > 0 else { return [field: value] }
      let power = log(target / 100) / log(-black / (white - black))
      return [field: value, "output_power": min(max(power, 1), 10)]
    // agx.c:1926-1941 and _update_pivot_x (:1115-1134): the pivot stays at
    // the same scene exposure, held within the new range
    case ("agx", "range_black_relative_ev"), ("agx", "range_white_relative_ev"):
      guard let black = values["range_black_relative_ev"], let white = values["range_white_relative_ev"],
            let x = values["curve_pivot_x"] else { return nil }
      let newBlack = field == "range_black_relative_ev" ? value : black
      let newWhite = field == "range_white_relative_ev" ? value : white
      let pivot = min(max(black + x * (white - black), newBlack), newWhite)
      return [field: value, "curve_pivot_x": (pivot - newBlack) / (newWhite - newBlack)]
    default:
      return nil
    }
  }
}
