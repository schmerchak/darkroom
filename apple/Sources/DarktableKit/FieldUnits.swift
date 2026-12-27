import Foundation

/// the units, scale and precision darktable shows a setting's number with,
/// where its parameter's description says nothing of them: exposure in EV,
/// a 0-1 fraction as a percentage, radians as degrees. darktable sets these
/// on each slider in gui_init (dt_bauhaus_slider_set_format, _factor,
/// _offset and _digits); they are restated here as the calls it makes, in
/// its order, because their effect depends on the order and the range
public enum FieldUnits {
  /// one of the calls darktable makes on a slider
  public enum Call: Sendable, Equatable {
    case format(String)
    case factor(Double)
    case offset(Double)
    case digits(Int)
  }

  /// how darktable shows `field` of `op`, given the module's values, or nil
  /// where it shows the stored number as it is
  public static func display(of field: ParamField, op: String, label: String,
                             values: [String: Double]) -> FieldDisplay? {
    guard let calls = table["\(op).\(field.name)"], let lo = field.min, let hi = field.max,
          lo < hi, hi - lo <= 1e6 else { return nil }
    let shown = emulate(calls, min: lo, max: hi, integer: field.kind == .int)
    if op == "agx", field.name == "curve_pivot_x" {
      // stored as a fraction of the way from black to white (agx.c:1098-1113,
      // _update_pivot_slider_settings). its default is middle gray, 0 EV
      guard let black = values["range_black_relative_ev"], let white = values["range_white_relative_ev"],
            white - black > 0, (white - black).isFinite else { return nil }
      return FieldDisplay(label: label, range: lo...hi, defaultValue: -black / (white - black), scale: white - black,
                          offset: black, unit: shown.unit, fractionLength: shown.digits)
    }
    return FieldDisplay(label: label, range: lo...hi, scale: shown.factor, offset: shown.offset,
                        unit: shown.unit, fractionLength: shown.digits)
  }

  /// what the calls leave a slider over min...max with, as bauhaus.c and
  /// imageop_gui.c set it up
  static func emulate(_ calls: [Call], min: Double, max: Double, integer: Bool)
    -> (factor: Double, offset: Double, unit: String, digits: Int) {
    // dt_bauhaus_slider_from_params (imageop_gui.c:76-93): the digits a
    // float's range needs, at least 2; none for an int. a range of nothing
    // (or none at all) has no log: the least, 2
    var digits = 0
    if !integer {
      let top = Swift.min(max - min, Swift.max(abs(min), abs(max)))
      let needed = -(log10(top / 100) + 0.1).rounded(.down)
      digits = Swift.max(2, needed.isFinite ? Int(needed) : 2)
    }
    var factor = 1.0, offset = 0.0, unit = ""
    for call in calls {
      switch call {
      // a percentage of a setting up to 10 is a fraction: shown times 100,
      // two digits fewer (bauhaus.c:3846-3860)
      case .format(let f):
        unit = f
        if f.contains("%"), abs(max) <= 10 {
          if factor == 1 { factor = 100 }
          digits -= 2
        }
      case .factor(let f): factor = f
      case .offset(let o): offset = o
      case .digits(let d): digits = d
      }
    }
    return (factor, offset, unit, Swift.max(digits, 0))
  }

  /// "op.param": darktable's calls on its slider, from each module's
  /// gui_init
  static let table: [String: [Call]] = [
    "agx.blue_inset": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2397-2401 _setup_purity_slider
    "agx.blue_outset": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2397-2401 _setup_purity_slider
    "agx.blue_rotation": [.format("°"), .digits(1), .factor(180 / Double.pi)], // agx.c:2422-2426 _setup_hue_slider
    "agx.blue_unrotation": [.format("°"), .digits(1), .factor(180 / Double.pi)], // agx.c:2422-2426 _setup_hue_slider
    "agx.curve_linear_ratio_above_pivot": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2145
    "agx.curve_linear_ratio_below_pivot": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2179
    "agx.curve_pivot_x": [.format(" EV"), .digits(2)], // agx.c:1987
    "agx.curve_pivot_y_linear_output": [.format("%"), .digits(2), .factor(100.0)], // agx.c:1996
    "agx.curve_target_display_black_ratio": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2188
    "agx.curve_target_display_white_ratio": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2154
    "agx.dynamic_range_scaling": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2239
    "agx.green_inset": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2397-2401 _setup_purity_slider
    "agx.green_outset": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2397-2401 _setup_purity_slider
    "agx.green_rotation": [.format("°"), .digits(1), .factor(180 / Double.pi)], // agx.c:2422-2426 _setup_hue_slider
    "agx.green_unrotation": [.format("°"), .digits(1), .factor(180 / Double.pi)], // agx.c:2422-2426 _setup_hue_slider
    "agx.hdr_purity": [.format("%"), .digits(0), .factor(100.0)], // agx.c:2170
    "agx.look_original_hue_mix_ratio": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2076
    "agx.look_saturation": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2069
    "agx.master_outset_ratio": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2563
    "agx.master_unrotation_ratio": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2571
    "agx.red_inset": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2397-2401 _setup_purity_slider
    "agx.red_outset": [.format("%"), .digits(2), .factor(100.0)], // agx.c:2397-2401 _setup_purity_slider
    "agx.red_rotation": [.format("°"), .digits(1), .factor(180 / Double.pi)], // agx.c:2422-2426 _setup_hue_slider
    "agx.red_unrotation": [.format("°"), .digits(1), .factor(180 / Double.pi)], // agx.c:2422-2426 _setup_hue_slider
    "ashift.f_length": [.digits(0), .format(" mm")], // ashift.c:6046
    "ashift.orthocorr": [.format("%")], // ashift.c:6055
    "ashift.rotation": [.format("°"), .factor(-1.0)], // ashift.c:6007
    "basicadj.exposure": [.format(" EV")], // basicadj.c:622
    "basicadj.middle_grey": [.format("%")], // basicadj.c:639
    "bloom.size": [.format("%")], // bloom.c:382
    "bloom.strength": [.format("%")], // bloom.c:390
    "bloom.threshold": [.format("%")], // bloom.c:386
    "blurs.angle": [.factor(-180 / Double.pi), .format("°")], // blurs.c:1000
    "blurs.radius": [.format(" px")], // blurs.c:979
    "blurs.rotation": [.factor(180 / Double.pi), .format("°")], // blurs.c:996
    "borders.frame_offset": [.digits(4), .format("%")], // borders.c:1033
    "borders.frame_size": [.digits(4), .format("%")], // borders.c:1027
    "borders.size": [.digits(4), .format("%")], // borders.c:964
    "channelmixerrgb.temperature": [.digits(0), .format(" K")], // channelmixerrgb.c:4912
    "clipping.angle": [.factor(-1.0), .format("°")], // clipping.c:2106
    "clipping.ch": [.digits(4), .factor(-100.0), .offset(100.0), .format("%")], // clipping.c:2261
    "clipping.cw": [.digits(4), .factor(-100.0), .offset(100.0), .format("%")], // clipping.c:2249
    "clipping.cx": [.digits(4), .format("%")], // clipping.c:2244
    "clipping.cy": [.digits(4), .format("%")], // clipping.c:2256
    "colorbalance.contrast": [.digits(4), .factor(-100.0), .offset(100.0), .format("%")], // colorbalance.c:1781
    "colorbalance.grey": [.format("%")], // colorbalance.c:1777
    "colorbalance.saturation": [.digits(4), .format("%")], // colorbalance.c:1764
    "colorbalance.saturation_out": [.digits(4), .format("%")], // colorbalance.c:1770
    "colorbalancergb.brilliance_global": [.digits(4), .format("%")], // colorbalancergb.c:1894
    "colorbalancergb.brilliance_highlights": [.digits(4), .format("%")], // colorbalancergb.c:1909
    "colorbalancergb.brilliance_midtones": [.digits(4), .format("%")], // colorbalancergb.c:1904
    "colorbalancergb.brilliance_shadows": [.digits(4), .format("%")], // colorbalancergb.c:1899
    "colorbalancergb.chroma_global": [.digits(4), .format("%")], // colorbalancergb.c:1847
    "colorbalancergb.chroma_highlights": [.digits(4), .format("%")], // colorbalancergb.c:1863
    "colorbalancergb.chroma_midtones": [.digits(4), .format("%")], // colorbalancergb.c:1858
    "colorbalancergb.chroma_shadows": [.digits(4), .format("%")], // colorbalancergb.c:1853
    "colorbalancergb.contrast": [.digits(4), .format("%")], // colorbalancergb.c:1838
    "colorbalancergb.global_C": [.digits(4), .format("%")], // colorbalancergb.c:1934
    "colorbalancergb.global_H": [.format("°")], // colorbalancergb.c:1929
    "colorbalancergb.global_Y": [.digits(4), .format("%")], // colorbalancergb.c:1922
    "colorbalancergb.grey_fulcrum": [.digits(4), .format("%")], // colorbalancergb.c:2066
    "colorbalancergb.highlights_C": [.digits(4), .format("%")], // colorbalancergb.c:1976
    "colorbalancergb.highlights_H": [.format("°")], // colorbalancergb.c:1971
    "colorbalancergb.highlights_Y": [.digits(4), .format("%")], // colorbalancergb.c:1964
    "colorbalancergb.highlights_weight": [.digits(4), .format("%")], // colorbalancergb.c:2046
    "colorbalancergb.hue_angle": [.format("°")], // colorbalancergb.c:1828
    "colorbalancergb.mask_grey_fulcrum": [.digits(4), .format("%")], // colorbalancergb.c:2033
    "colorbalancergb.midtones_C": [.digits(4), .format("%")], // colorbalancergb.c:1997
    "colorbalancergb.midtones_H": [.format("°")], // colorbalancergb.c:1992
    "colorbalancergb.midtones_Y": [.digits(4), .format("%")], // colorbalancergb.c:1985
    "colorbalancergb.saturation_global": [.digits(4), .format("%")], // colorbalancergb.c:1871
    "colorbalancergb.saturation_highlights": [.digits(4), .format("%")], // colorbalancergb.c:1886
    "colorbalancergb.saturation_midtones": [.digits(4), .format("%")], // colorbalancergb.c:1881
    "colorbalancergb.saturation_shadows": [.digits(4), .format("%")], // colorbalancergb.c:1876
    "colorbalancergb.shadows_C": [.digits(4), .format("%")], // colorbalancergb.c:1955
    "colorbalancergb.shadows_H": [.format("°")], // colorbalancergb.c:1950
    "colorbalancergb.shadows_Y": [.digits(4), .format("%")], // colorbalancergb.c:1943
    "colorbalancergb.shadows_weight": [.digits(4), .format("%")], // colorbalancergb.c:2020
    "colorbalancergb.vibrance": [.digits(4), .format("%")], // colorbalancergb.c:1832
    "colorbalancergb.white_fulcrum": [.format(" EV")], // colorbalancergb.c:2061
    "colorequal.bright_blue": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2069-2071
    "colorequal.bright_cyan": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2069-2071
    "colorequal.bright_green": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2069-2071
    "colorequal.bright_lavender": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2069-2071
    "colorequal.bright_magenta": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2069-2071
    "colorequal.bright_orange": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2069-2071
    "colorequal.bright_red": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2069-2071
    "colorequal.bright_yellow": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2069-2071
    "colorequal.chroma_size": [.digits(1), .format(" px")], // colorequal.c:3933
    "colorequal.hue_blue": [.format("°"), .digits(2)], // colorequal.c:2056-2057
    "colorequal.hue_cyan": [.format("°"), .digits(2)], // colorequal.c:2056-2057
    "colorequal.hue_green": [.format("°"), .digits(2)], // colorequal.c:2056-2057
    "colorequal.hue_lavender": [.format("°"), .digits(2)], // colorequal.c:2056-2057
    "colorequal.hue_magenta": [.format("°"), .digits(2)], // colorequal.c:2056-2057
    "colorequal.hue_orange": [.format("°"), .digits(2)], // colorequal.c:2056-2057
    "colorequal.hue_red": [.format("°"), .digits(2)], // colorequal.c:2056-2057
    "colorequal.hue_shift": [.format("°"), .digits(0)], // colorequal.c:3825
    "colorequal.hue_yellow": [.format("°"), .digits(2)], // colorequal.c:2056-2057
    "colorequal.param_size": [.digits(1), .format(" px")], // colorequal.c:3960
    "colorequal.sat_blue": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2042-2044
    "colorequal.sat_cyan": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2042-2044
    "colorequal.sat_green": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2042-2044
    "colorequal.sat_lavender": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2042-2044
    "colorequal.sat_magenta": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2042-2044
    "colorequal.sat_orange": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2042-2044
    "colorequal.sat_red": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2042-2044
    "colorequal.sat_yellow": [.format("%"), .offset(-100.0), .digits(2)], // colorequal.c:2042-2044
    "colorequal.threshold": [.digits(3), .format("%")], // colorequal.c:3940
    "colorequal.white_level": [.format(" EV")], // colorequal.c:3918
    "colorize.hue": [.factor(360.0), .format("°")], // colorize.c:346
    "colorize.lightness": [.format("%")], // colorize.c:364
    "colorize.saturation": [.format("%")], // colorize.c:358
    "colorize.source_lightness_mix": [.format("%")], // colorize.c:368
    "colormapping.dominance": [.format("%")], // colormapping.c:1023
    "colormapping.equalization": [.format("%")], // colormapping.c:1027
    "colorreconstruction.hue": [.factor(360.0), .format("°")], // colorreconstruction.c:1221
    "colorzones.strength": [.format("%")], // colorzones.c:2730
    "contrastntexture.gain_coarse": [.digits(2), .format("%"), .factor(100.0)], // contrastntexture.c:1169
    "contrastntexture.gain_fine": [.digits(2), .format("%"), .factor(100.0)], // contrastntexture.c:1169
    "contrastntexture.gain_medium": [.digits(2), .format("%"), .factor(100.0)], // contrastntexture.c:1169
    "contrastntexture.halo_control": [.digits(2), .format("%"), .factor(100.0)], // contrastntexture.c:1206
    "crop.ch": [.digits(4), .factor(-100.0), .offset(100.0), .format("%")], // crop.c:1505
    "crop.cw": [.digits(4), .factor(-100.0), .offset(100.0), .format("%")], // crop.c:1491
    "crop.cx": [.digits(4), .format("%")], // crop.c:1485
    "crop.cy": [.digits(4), .format("%")], // crop.c:1499
    "demosaic.cs_boost": [.digits(2), .format(" px")], // demosaic.c:2200
    "demosaic.cs_center": [.format("%"), .digits(0)], // demosaic.c:2207
    "demosaic.cs_radius": [.digits(2), .format(" px")], // demosaic.c:2183
    "diffuse.anisotropy_first": [.digits(4), .format("%")], // diffuse.c:1882
    "diffuse.anisotropy_fourth": [.digits(4), .format("%")], // diffuse.c:1909
    "diffuse.anisotropy_second": [.digits(4), .format("%")], // diffuse.c:1891
    "diffuse.anisotropy_third": [.digits(4), .format("%")], // diffuse.c:1900
    "diffuse.first": [.digits(4), .format("%")], // diffuse.c:1840
    "diffuse.fourth": [.digits(4), .format("%")], // diffuse.c:1870
    "diffuse.radius": [.format(" px")], // diffuse.c:1828
    "diffuse.radius_center": [.format(" px")], // diffuse.c:1818
    "diffuse.second": [.digits(4), .format("%")], // diffuse.c:1850
    "diffuse.sharpness": [.digits(3), .format("%")], // diffuse.c:1920
    "diffuse.third": [.digits(4), .format("%")], // diffuse.c:1860
    "diffuse.threshold": [.format("%")], // diffuse.c:1947
    "enlargecanvas.percent_bottom": [.format("%")], // enlargecanvas.c:515
    "enlargecanvas.percent_left": [.format("%")], // enlargecanvas.c:497
    "enlargecanvas.percent_right": [.format("%")], // enlargecanvas.c:503
    "enlargecanvas.percent_top": [.format("%")], // enlargecanvas.c:509
    "exposure.black": [.digits(4)], // exposure.c:1304
    "exposure.deflicker_percentile": [.format("%")], // exposure.c:1267
    "exposure.deflicker_target_level": [.format(" EV")], // exposure.c:1274
    "exposure.exposure": [.digits(3), .format(" EV")], // exposure.c:1257
    "filmicrgb.balance": [.format("%")], // filmicrgb.c:4524
    "filmicrgb.black_point_source": [.format(" EV")], // filmicrgb.c:4400
    "filmicrgb.black_point_target": [.digits(4), .format("%")], // filmicrgb.c:4544
    "filmicrgb.grey_point_source": [.format("%")], // filmicrgb.c:4377
    "filmicrgb.grey_point_target": [.digits(4), .format("%")], // filmicrgb.c:4551
    "filmicrgb.latitude": [.format("%")], // filmicrgb.c:4515
    "filmicrgb.reconstruct_bloom_vs_details": [.format("%")], // filmicrgb.c:4475
    "filmicrgb.reconstruct_feather": [.format(" EV")], // filmicrgb.c:4447
    "filmicrgb.reconstruct_grey_vs_color": [.format("%")], // filmicrgb.c:4487
    "filmicrgb.reconstruct_structure_vs_texture": [.format("%")], // filmicrgb.c:4464
    "filmicrgb.reconstruct_threshold": [.format(" EV")], // filmicrgb.c:4437
    "filmicrgb.saturation": [.format("%")], // filmicrgb.c:4532
    "filmicrgb.security_factor": [.format("%")], // filmicrgb.c:4410
    "filmicrgb.white_point_source": [.format(" EV")], // filmicrgb.c:4389
    "filmicrgb.white_point_target": [.digits(4), .format("%")], // filmicrgb.c:4558
    "graduatednd.density": [.format(" EV")], // graduatednd.c:1032
    "graduatednd.hardness": [.format("%")], // graduatednd.c:1036
    "graduatednd.hue": [.factor(360.0), .format("°")], // graduatednd.c:1047
    "graduatednd.rotation": [.format("°"), .factor(-1.0)], // graduatednd.c:1041
    "graduatednd.saturation": [.format("%")], // graduatednd.c:1059
    "grain.midtones_bias": [.format("%")], // grain.c:729
    "grain.scale": [.factor(213.2), .digits(0), .format(" ISO")], // grain.c:719
    "grain.strength": [.format("%")], // grain.c:725
    "highlights.candidating": [.format("%"), .digits(0)], // highlights.c:1406
    "highlights.solid_color": [.format("%")], // highlights.c:1433
    "highlights.strength": [.format("%"), .digits(0)], // highlights.c:1419
    "highpass.contrast": [.format("%")], // highpass.c:358
    "highpass.sharpness": [.format("%")], // highpass.c:354
    "levels.black": [.format("%")], // levels.c:676
    "levels.gray": [.format("%")], // levels.c:680
    "levels.white": [.format("%")], // levels.c:684
    "lowlight.blueness": [.format("%")], // lowlight.c:814
    "negadoctor.Dmin[0]": [.digits(4), .format("%"), .factor(100)], // negadoctor.c:858-860
    "negadoctor.Dmin[1]": [.digits(4), .format("%"), .factor(100)], // negadoctor.c:868-870
    "negadoctor.Dmin[2]": [.digits(4), .format("%"), .factor(100)], // negadoctor.c:878-880
    "negadoctor.D_max": [.format(" dB")], // negadoctor.c:891
    "negadoctor.black": [.digits(4), .factor(100), .format("%")], // negadoctor.c:981
    "negadoctor.exposure": [.format(" EV")], // negadoctor.c:1004
    "negadoctor.offset": [.format(" dB")], // negadoctor.c:899
    "negadoctor.soft_clip": [.factor(100), .digits(4), .format("%")], // negadoctor.c:993
    "nlmeans.chroma": [.format("%")], // nlmeans.c:451
    "nlmeans.luma": [.format("%")], // nlmeans.c:448
    "nlmeans.strength": [.digits(0), .format("%")], // nlmeans.c:443
    "overlay.opacity": [.format("%")], // overlay.c:1606
    "overlay.rotate": [.format("°"), .factor(-1.0)], // overlay.c:1612
    "overlay.scale": [.format("%")], // overlay.c:1617
    "primaries.achromatic_tint_hue": [.format("°"), .digits(1), .factor(180 / Double.pi)], // primaries.c:392
    "primaries.achromatic_tint_purity": [.format("%"), .digits(1), .factor(100.0)], // primaries.c:398
    "primaries.blue_hue": [.format("°"), .digits(1), .factor(180 / Double.pi)], // primaries.c:353-363 _setup_hue_slider
    "primaries.blue_purity": [.format("%"), .digits(1), .factor(100.0), .offset(-100.0)], // primaries.c:365-377 _setup_purity_slider
    "primaries.green_hue": [.format("°"), .digits(1), .factor(180 / Double.pi)], // primaries.c:353-363 _setup_hue_slider
    "primaries.green_purity": [.format("%"), .digits(1), .factor(100.0), .offset(-100.0)], // primaries.c:365-377 _setup_purity_slider
    "primaries.red_hue": [.format("°"), .digits(1), .factor(180 / Double.pi)], // primaries.c:353-363 _setup_hue_slider
    "primaries.red_purity": [.format("%"), .digits(1), .factor(100.0), .offset(-100.0)], // primaries.c:365-377 _setup_purity_slider
    "profile_gamma.dynamic_range": [.format(" EV")], // profile_gamma.c:629
    "profile_gamma.grey_point": [.format("%")], // profile_gamma.c:618
    "profile_gamma.security_factor": [.format("%")], // profile_gamma.c:636
    "profile_gamma.shadows_range": [.format(" EV")], // profile_gamma.c:623
    "relight.ev": [.format(" EV")], // relight.c:248
    "retouch.blur_radius": [.format(" px")], // retouch.c:2728
    "retouch.fill_brightness": [.digits(4), .format("%")], // retouch.c:2715
    "satcurvergb.gf_radius": [.format("px"), .digits(1)], // satcurvergb.c:2201
    "satcurvergb.noise_protection": [.digits(2), .format("%")], // satcurvergb.c:2236
    "shadhi.compress": [.format("%")], // shadhi.c:685
    "shadhi.highlights_ccorrect": [.format("%")], // shadhi.c:689
    "shadhi.shadows_ccorrect": [.format("%")], // shadhi.c:687
    "sigmoid.blue_inset": [.format("%"), .digits(1), .factor(100.0)], // sigmoid.c:979-990 SETUP_COLOR_COMBO
    "sigmoid.blue_rotation": [.format("°"), .digits(1), .factor(180 / Double.pi)], // sigmoid.c:979-990 SETUP_COLOR_COMBO
    "sigmoid.display_black_target": [.digits(4), .format("%")], // sigmoid.c:1018
    "sigmoid.display_white_target": [.format("%")], // sigmoid.c:1024
    "sigmoid.green_inset": [.format("%"), .digits(1), .factor(100.0)], // sigmoid.c:979-990 SETUP_COLOR_COMBO
    "sigmoid.green_rotation": [.format("°"), .digits(1), .factor(180 / Double.pi)], // sigmoid.c:979-990 SETUP_COLOR_COMBO
    "sigmoid.hue_preservation": [.format("%")], // sigmoid.c:961
    "sigmoid.purity": [.format("%"), .digits(0), .factor(100.0)], // sigmoid.c:1005
    "sigmoid.red_inset": [.format("%"), .digits(1), .factor(100.0)], // sigmoid.c:979-990 SETUP_COLOR_COMBO
    "sigmoid.red_rotation": [.format("°"), .digits(1), .factor(180 / Double.pi)], // sigmoid.c:979-990 SETUP_COLOR_COMBO
    "soften.amount": [.format("%")], // soften.c:384
    "soften.brightness": [.format(" EV")], // soften.c:380
    "soften.saturation": [.format("%")], // soften.c:376
    "soften.size": [.format("%")], // soften.c:372
    "spektrafilm.boost_ev": [.format(" EV")], // spektrafilm.c:6769
    "spektrafilm.couplers_diffusion_um": [.format(" µm")], // spektrafilm.c:6384
    "spektrafilm.couplers_tail_um": [.format(" µm")], // spektrafilm.c:6392
    "spektrafilm.development_min": [.format(" min")], // spektrafilm.c:6329
    "spektrafilm.exposure_ev": [.format(" EV")], // spektrafilm.c:6313
    "spektrafilm.film_format_mm": [.format(" mm")], // spektrafilm.c:6285
    "spektrafilm.filter_m": [.format(" CC")], // spektrafilm.c:6571
    "spektrafilm.filter_y": [.format(" CC")], // spektrafilm.c:6576
    "spektrafilm.preflash_m_shift": [.format(" CC")], // spektrafilm.c:6597
    "spektrafilm.preflash_y_shift": [.format(" CC")], // spektrafilm.c:6603
    "spektrafilm.print_development_min": [.format(" min")], // spektrafilm.c:6542
    "spektrafilm.print_exposure_ev": [.format(" EV")], // spektrafilm.c:6523
    "spektrafilm.protect_ev": [.format(" EV")], // spektrafilm.c:6782
    "spektrafilm.push_pull_stops": [.format(" stops")], // spektrafilm.c:6320
    "splittoning.balance": [.digits(4), .factor(-100.0), .offset(+100.0)], // splittoning.c:521
    "splittoning.compress": [.format("%")], // splittoning.c:529
    "splittoning.highlight_hue": [.factor(360.0), .format("°")], // splittoning.c:497
    "splittoning.shadow_hue": [.factor(360.0), .format("°")], // splittoning.c:491
    "toneequal.blacks": [.format(" EV")], // toneequal.c:3803
    "toneequal.blending": [.format("%")], // toneequal.c:3919
    "toneequal.contrast_boost": [.format(" EV")], // toneequal.c:3878
    "toneequal.deep_blacks": [.format(" EV")], // toneequal.c:3800
    "toneequal.exposure_boost": [.format(" EV")], // toneequal.c:3868
    "toneequal.highlights": [.format(" EV")], // toneequal.c:3812
    "toneequal.midtones": [.format(" EV")], // toneequal.c:3809
    "toneequal.noise": [.format(" EV")], // toneequal.c:3794
    "toneequal.quantization": [.format(" EV")], // toneequal.c:3939
    "toneequal.shadows": [.format(" EV")], // toneequal.c:3806
    "toneequal.speculars": [.format(" EV")], // toneequal.c:3818
    "toneequal.ultra_deep_blacks": [.format(" EV")], // toneequal.c:3797
    "toneequal.whites": [.format(" EV")], // toneequal.c:3815
    "velvia.strength": [.format("%")], // velvia.c:280
    "vibrance.amount": [.format("%")], // vibrance.c:198
    "vignette.falloff_scale": [.format("%")], // vignette.c:1073
    "vignette.scale": [.format("%")], // vignette.c:1072
    "watermark.opacity": [.format("%")], // watermark.c:1502
    "watermark.rotate": [.format("°"), .factor(-1.0)], // watermark.c:1508
    "watermark.scale": [.format("%")], // watermark.c:1513
  ]
}
