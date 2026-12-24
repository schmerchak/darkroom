import Foundation

extension Comparable {
  /// the nearest value in the range. NaN stays NaN
  public func held(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

/// what a numeric setting's slider spans, and what can be typed into its
/// field. the slider covers an everyday stretch, as darktable's do (its
/// soft range, dt_bauhaus_slider_set_soft_range); a typed value may go
/// beyond it up to the parameter's limits, and the slider then stretches
/// to show it, as darktable's does (bauhaus.c:3712-3715, dt_bauhaus_slider_set)
public struct SliderRange: Sendable, Equatable {
  /// the stretch the slider covers, in the parameter's units
  public let everyday: ClosedRange<Double>
  /// the most a typed value can be: the parameter's own limits
  public let limits: ClosedRange<Double>

  public init(everyday: ClosedRange<Double>, limits: ClosedRange<Double>) {
    let lo = everyday.lowerBound.held(to: limits)
    let hi = max(min(everyday.upperBound, limits.upperBound), lo)
    self.everyday = lo < hi ? lo...hi : limits
    self.limits = limits
  }

  /// the slider's span while it shows `value`: the everyday stretch, out
  /// to the value where it lies beyond
  public func span(showing value: Double) -> ClosedRange<Double> {
    let v = typed(value)
    return min(everyday.lowerBound, v)...max(everyday.upperBound, v)
  }

  /// a typed value as it is set: kept exactly, but within the limits
  public func typed(_ value: Double) -> Double { value.held(to: limits) }

  /// the slider of `field` of `op`: its everyday stretch from the table,
  /// within `display`'s range if it has one, else the parameter's. nil
  /// for a field no slider can show
  public static func of(_ field: ParamField, op: String, display: FieldDisplay?) -> SliderRange? {
    let limits: ClosedRange<Double>
    if let range = display?.range {
      limits = range
    } else {
      // fields without a declared range get their type's full range, which
      // no slider can use
      guard let lo = field.min, let hi = field.max, lo < hi, hi - lo <= 1e6 else { return nil }
      limits = lo...hi
    }
    return SliderRange(everyday: table["\(op).\(field.name)"] ?? limits, limits: limits)
  }

  private static let degree = Double.pi / 180

  /// "op.param": the everyday stretch, in the parameter's units. darktable's
  /// soft range from each module's gui_init, where it sets one, except
  /// where marked otherwise. a soft_max or soft_min alone keeps the
  /// parameter's other limit. ranges darktable computes as it goes (crop
  /// and spektrafilm's development time) are left out
  static let table: [String: ClosedRange<Double>] = [
    "agx.curve_contrast_around_pivot": 0.1...5, // agx.c:2008
    "agx.curve_gamma": 1...5, // agx.c:2204
    "agx.curve_shoulder_power": 1...5, // agx.c:2014
    "agx.curve_target_display_black_ratio": 0...0.025, // agx.c:2191
    "agx.curve_target_display_white_ratio": 0.5...1, // agx.c:2154
    "agx.curve_toe_power": 1...5, // agx.c:2032
    "agx.dynamic_range_scaling": -0.5...0.5, // agx.c:2239, soft max
    "agx.look_brightness": 0...2, // agx.c:2065
    "agx.look_lift": -0.5...0.5, // agx.c:2061
    "agx.look_saturation": 0...2, // agx.c:2072
    "agx.look_slope": 0...2, // agx.c:2056
    "agx.range_black_relative_ev": -20...(-1), // agx.c:2232
    "agx.range_white_relative_ev": 1...10, // agx.c:2223
    "ashift.crop_factor": 1...2, // ashift.c:6052
    "ashift.f_length": 10...1000, // ashift.c:6046
    "ashift.lensshift_h": -1...1, // ashift.c:6035, LENSSHIFT_RANGE (:56)
    "ashift.lensshift_v": -1...1, // ashift.c:6031
    "ashift.rotation": -10...10, // ashift.c:6009, ROTATION_RANGE (:54)
    "ashift.shear": -0.2...0.2, // ashift.c:6039, SHEAR_RANGE (:58)
    "blurs.radius": 4...64, // blurs.c:987, soft max
    "cacorrectrgb.radius": 1...20, // cacorrectrgb.c:904
    "channelmixerrgb.gamut": 0...4, // channelmixerrgb.c:4937, soft max
    // darktable: 3000-7000 K (channelmixerrgb.c:4912). widened to take in
    // household tungsten (2700 K) and open shade (up to about 10000 K)
    "channelmixerrgb.temperature": 2500...10000,
    "colorbalance.contrast": 0.5...1.5, // colorbalance.c:1781
    "colorbalance.saturation": 0.5...1.5, // colorbalance.c:1764
    "colorbalance.saturation_out": 0.5...1.5, // colorbalance.c:1770
    "colorbalancergb.chroma_global": -0.5...0.5, // colorbalancergb.c:1847
    "colorbalancergb.contrast": -0.5...0.5, // colorbalancergb.c:1838
    "colorbalancergb.global_C": 0...0.01, // colorbalancergb.c:1934
    "colorbalancergb.global_Y": -0.05...0.05, // colorbalancergb.c:1922
    "colorbalancergb.grey_fulcrum": 0.1...0.5, // colorbalancergb.c:2066
    "colorbalancergb.highlights_C": 0...0.2, // colorbalancergb.c:1976
    "colorbalancergb.highlights_Y": -0.5...0.5, // colorbalancergb.c:1964
    "colorbalancergb.midtones_C": 0...0.1, // colorbalancergb.c:1997
    "colorbalancergb.midtones_Y": -0.25...0.25, // colorbalancergb.c:1985
    "colorbalancergb.shadows_C": 0...0.5, // colorbalancergb.c:1955
    "colorbalancergb.shadows_Y": -1...1, // colorbalancergb.c:1943
    "colorbalancergb.vibrance": -0.5...0.5, // colorbalancergb.c:1832
    "colorbalancergb.white_fulcrum": -2...2, // colorbalancergb.c:2061
    "colorequal.white_level": -2...2, // colorequal.c:3918
    "contrastntexture.gain_coarse": -1...1.5, // contrastntexture.c:1168
    "contrastntexture.gain_fine": -1...1.5, // contrastntexture.c:1168
    "contrastntexture.gain_highlights": -2...2, // contrastntexture.c:1194
    "contrastntexture.gain_medium": -1...1.5, // contrastntexture.c:1168
    "contrastntexture.gain_shadows": -2...2, // contrastntexture.c:1198
    "contrastntexture.halo_control": -5...5, // contrastntexture.c:1206
    "contrastntexture.noise_bias": 0...0.2, // contrastntexture.c:1215
    "denoiseprofile.bias": -10...10, // denoiseprofile.c:3759
    "denoiseprofile.central_pixel_weight": 0...1, // denoiseprofile.c:3656, soft max
    "denoiseprofile.overshooting": 0.001...4, // denoiseprofile.c:3753, soft max
    "denoiseprofile.radius": 0...8, // denoiseprofile.c:3649
    "denoiseprofile.scattering": 0...1, // denoiseprofile.c:3654, soft max
    "denoiseprofile.strength": 0.001...4, // denoiseprofile.c:3755, soft max
    "diffuse.iterations": 1...128, // diffuse.c:1809
    "diffuse.radius": 1...512, // diffuse.c:1828
    "diffuse.radius_center": 0...512, // diffuse.c:1818
    "diffuse.sharpness": -0.25...0.25, // diffuse.c:1921
    "exposure.black": -0.1...0.1, // exposure.c:1305
    // darktable gives no soft range (exposure.c:1273), so the slider spans
    // -18 to +18 EV. the user's choice: -10 to 0 EV
    "exposure.deflicker_target_level": -10...0,
    // darktable: -3 to +4 EV (exposure.c:1259). the user's choice: a
    // symmetric -5 to +5 EV
    "exposure.exposure": -5...5,
    "filmicrgb.black_point_source": -14...(-3), // filmicrgb.c:4400
    "filmicrgb.contrast": 0.5...3, // filmicrgb.c:4501
    "filmicrgb.grey_point_source": 0.1...36, // filmicrgb.c:4377
    "filmicrgb.latitude": 0.1...90, // filmicrgb.c:4515
    "filmicrgb.saturation": -50...50, // filmicrgb.c:4532
    "filmicrgb.security_factor": -50...50, // filmicrgb.c:4410, soft max
    "filmicrgb.white_point_source": 2...8, // filmicrgb.c:4389
    "filmicrgb.white_point_target": 0...100, // filmicrgb.c:4558, soft max
    "nlmeans.radius": 0...4, // nlmeans.c:439, soft max
    "nlmeans.strength": 0...100, // nlmeans.c:443, soft max
    "overlay.scale": 1...100, // overlay.c:1617, soft max
    "primaries.achromatic_tint_purity": 0...0.2, // primaries.c:401
    "primaries.blue_hue": -20 * degree...20 * degree, // primaries.c:361 _setup_hue_slider
    "primaries.blue_purity": 0.5...1.5, // primaries.c:375 _setup_purity_slider
    "primaries.green_hue": -20 * degree...20 * degree, // primaries.c:361
    "primaries.green_purity": 0.5...1.5, // primaries.c:375
    "primaries.red_hue": -20 * degree...20 * degree, // primaries.c:361
    "primaries.red_purity": 0.5...1.5, // primaries.c:375
    "profile_gamma.dynamic_range": 0.5...16, // profile_gamma.c:629
    "profile_gamma.shadows_range": -16...0, // profile_gamma.c:623, soft max
    "rawdenoise.threshold": 0...0.1, // rawdenoise.c:1024, soft max
    "rawprepare.bottom": 0...256, // rawprepare.c:1094, soft max
    "rawprepare.left": 0...256, // rawprepare.c:1082, soft max
    "rawprepare.raw_white_point": 0...16384, // rawprepare.c:1069, soft max
    "rawprepare.right": 0...256, // rawprepare.c:1090, soft max
    "rawprepare.top": 0...256, // rawprepare.c:1086, soft max
    "sharpen.radius": 0...8, // sharpen.c:418, soft max
    "sigmoid.blue_inset": 0...0.5, // sigmoid.c:984 SETUP_COLOR_COMBO
    "sigmoid.display_black_target": 0...1, // sigmoid.c:1018
    "sigmoid.display_white_target": 50...100, // sigmoid.c:1024
    "sigmoid.green_inset": 0...0.5, // sigmoid.c:984
    "sigmoid.middle_grey_contrast": 0.7...3, // sigmoid.c:948
    "sigmoid.red_inset": 0...0.5, // sigmoid.c:984
    "spektrafilm.exposure_ev": -4...4, // spektrafilm.c:6313
    "spektrafilm.film_format_mm": 8...130, // spektrafilm.c:6288
    "spektrafilm.film_gamma_factor": 0.25...2, // spektrafilm.c:6337
    "spektrafilm.film_gamma_factor_fast": 0.25...2, // spektrafilm.c:6343
    "spektrafilm.film_gamma_factor_slow": 0.25...2, // spektrafilm.c:6349
    "spektrafilm.grain_amount": 0...2, // spektrafilm.c:6660
    "spektrafilm.grain_density_min": 0.25...2.5, // spektrafilm.c:6682
    "spektrafilm.grain_granularity": 0.25...2.5, // spektrafilm.c:6653
    "spektrafilm.grain_uniformity": 0.9...1.02, // spektrafilm.c:6667
    "spektrafilm.grain_usm_amount": 0...2, // spektrafilm.c:6710
    "spektrafilm.grain_usm_sigma": 0...3, // spektrafilm.c:6704
    "spektrafilm.halation_amount": 0...2, // spektrafilm.c:6752
    "spektrafilm.preflash_exposure": 0...0.5, // spektrafilm.c:6590
    "spektrafilm.scan_black_level": -0.1...0.1, // spektrafilm.c:6853
    "spektrafilm.scan_white_level": 0.8...1, // spektrafilm.c:6866
    "spektrafilm.scatter_scale": 0.2...1.5, // spektrafilm.c:6743
    "toneequal.blending": 1...45, // toneequal.c:3919
    "toneequal.contrast_boost": -2...2, // toneequal.c:3878
    "toneequal.exposure_boost": -4...4, // toneequal.c:3868
    "toneequal.feathering": 0.1...50, // toneequal.c:3928
    "toneequal.iterations": 1...5, // toneequal.c:3912, soft max
    "watermark.scale": 1...100, // watermark.c:1513, soft max
  ]
}

extension SliderRange {
  /// the setting a number typed into the field sets: read in the units the
  /// field shows, kept exactly, held to the limits. nil if it is not a number
  public func typed(_ text: String, display: FieldDisplay?, format: ValueFormat) -> Double? {
    guard let shown = try? format.parseStrategy.parse(text) else { return nil }
    return typed(display?.stored(shown) ?? shown)
  }
}

extension ValueFormat {
  /// how a setting's number is shown: in its display's precision, or two
  /// decimals, none for a whole number; its unit may be typed
  public static func of(_ field: ParamField, display: FieldDisplay?) -> ValueFormat {
    ValueFormat(fractionLength: display?.fractionLength ?? (field.kind == .int ? 0 : 2), unit: display?.unit ?? "")
  }
}
