/// which of a module's settings apply, given its other settings and the
/// image. introspection describes each parameter but not how they depend
/// on each other; darktable's GTK modules hide and show their widgets in
/// gui_changed(). the rules below restate those, module by module, and
/// cite where each came from so they can be checked after an upstream merge.
/// where darktable grays a widget out (gtk_widget_set_sensitive) instead,
/// the rules hide it: the inspector shows what can be done at the moment.
/// the control that brings a hidden setting back always stays shown
public enum ParamRules {
  /// the fields to show, in the module's order
  public static func visibleFields(of module: ModuleInfo, values: [String: Double],
                                   image: ImageTraits, pipe: PipeOrder? = nil,
                                   others: [String: [OtherModule]] = [:]) -> [ParamField] {
    let context = Context(values: values, image: image, pipe: pipe, module: module.id, others: others)
    let rule = rules[module.op]
    return module.fields.filter { field in
      // a menu of undescribed values only: darktable never shows it as one
      if field.kind == .choice, !field.options.contains(where: { !$0.legacy }) { return false }
      return rule?.visible(field.name, context) ?? true
    }
  }

  /// the choices to offer for a menu: described ones the image allows, and
  /// the current value even if it is neither, as darktable keeps it
  public static func options(of field: ParamField, in module: ModuleInfo,
                             values: [String: Double], image: ImageTraits,
                             pipe: PipeOrder? = nil,
                             others: [String: [OtherModule]] = [:]) -> [ParamField.Option] {
    let context = Context(values: values, image: image, pipe: pipe, module: module.id, others: others)
    let current = Int(values[field.name] ?? field.value)
    let allow = rules[module.op]?.allows
    return field.options.filter { option in
      option.value == current
        || (!option.legacy && (allow?(field.name, option.value, context) ?? true))
    }
  }

  /// the modules whose settings a module's rules read, by operation. only
  /// these are passed as `others`: reading every module's live values would
  /// redraw every module on each edit
  public static func consulted(by op: String) -> Set<String> {
    switch op {
    case "temperature": ["channelmixerrgb"]
    default: []
    }
  }

  /// another module's instance, as a rule reads it
  public struct OtherModule: Sendable {
    public let enabled: Bool
    public let values: [String: Double]
    public init(enabled: Bool, values: [String: Double]) {
      self.enabled = enabled
      self.values = values
    }
  }

  /// a line saying where settings another module took over are set, so
  /// hiding them does not lose them
  public static func note(of module: ModuleInfo, image: ImageTraits,
                          others: [String: [OtherModule]]) -> String? {
    switch module.op {
    case "temperature" where colorCalibrationAdapts(image: image, others: others):
      "Color calibration sets the white balance."
    default: nil
    }
  }

  // develop.c dt_dev_cat_overrides_wb(): an enabled color calibration
  // adapts to an illuminant of its own (channelmixerrgb.c _applies_cat()
  // and _cat_proxy_source()). white balance's coefficients are then a
  // fixed camera reference, and temperature.c _update_controls_lock()
  // grays them out
  static func colorCalibrationAdapts(image: ImageTraits, others: [String: [OtherModule]]) -> Bool {
    guard !image.contains(.monochrome) else { return false }
    return (others["channelmixerrgb"] ?? []).contains { m in
      let illuminant = Int(m.values["illuminant"] ?? 0)
      let forced = illuminant == 10 || illuminant == 11
      let applies = m.enabled && !(illuminant == 0 || (Int(m.values["adaptation"] ?? 0) == 4 && !forced))
      return applies && illuminant != 11
    }
  }

  struct Context: Sendable {
    let values: [String: Double]
    let image: ImageTraits
    /// nil when not known: rules then assume darktable's default order
    let pipe: PipeOrder?
    /// the module's id, to find it in the pipe
    let module: String
    /// the modules consulted(by:) this one
    let others: [String: [OtherModule]]
    subscript(_ name: String) -> Double { values[name] ?? 0 }
    func on(_ name: String) -> Bool { self[name] != 0 }
    func `is`(_ name: String, _ value: Int) -> Bool { Int(self[name]) == value }
  }

  struct Rule: Sendable {
    var visible: @Sendable (String, Context) -> Bool = { _, _ in true }
    var allows: (@Sendable (String, Int, Context) -> Bool)? = nil
  }

  static let rules: [String: Rule] = [
    // exposure.c gui_changed: a stack shows the manual or the deflicker page.
    // gui_update: highlight preservation for cameras that used it
    "exposure": Rule(
      visible: { field, c in
        switch field {
        case "exposure", "compensate_exposure_bias": c.is("mode", 0)
        case "compensate_hilite_pres": c.is("mode", 0) && c.image.contains(.highlightPreservation)
        case "deflicker_percentile", "deflicker_target_level": c.is("mode", 1)
        // gui_update: deflicker measures a raw's integer histogram. an edit
        // already in automatic mode keeps the menu, as the way back
        case "mode": c.image.contains(.integerRaw) || !c.is("mode", 0)
        default: true
        }
      }),

    // highlights.c gui_changed
    "highlights": Rule(
      visible: { field, c in
        let laplacian = c.image.contains(.bayer) && c.is("mode", 3)
        let segmentation = c.is("mode", 4)
        let recovery = segmentation && !c.is("recovery", 0)
        switch field {
        case "noise_level": return laplacian || recovery
        case "iterations", "scales", "solid_color": return laplacian
        case "candidating", "combine", "recovery": return segmentation
        case "strength": return recovery
        default: return true
        }
      },
      // guided laplacians needs a Bayer sensor; LCh, inpaint and
      // segmentation a color filter array
      allows: { field, value, c in
        guard field == "mode" else { return true }
        switch value {
        case 3: return c.image.contains(.bayer)
        case 1, 2, 4: return !c.image.isDisjoint(with: [.bayer, .xtrans, .bayer4])
        default: return true
        }
      }),

    // rawprepare.c gui_update: the flat field from DNG gain maps it can
    // apply. the black levels are an array, without a control here
    "rawprepare": Rule(visible: { field, c in field != "flat_field" || c.image.contains(.dngGainMap) }),

    // demosaic.c gui_changed and gui_init, which splits one method menu
    // into one per sensor type
    "demosaic": Rule(
      visible: { field, c in
        let method = Int(c["demosaicing_method"])
        let bayer = c.image.contains(.bayer), bayer4 = c.image.contains(.bayer4)
        let mono = c.image.contains(.monochrome) && c.image.contains(.sraw)
        let passing = [3, 4, 1027, 1029].contains(method)
        let dual = method & 2048 != 0 && !bayer4 && !mono
        switch field {
        case "median_thrs": return bayer && method == 0
        case "green_eq": return !passing && bayer
        case "color_smoothing": return !passing && !bayer4 && !dual && !mono
        case "dual_thrs": return dual
        case "lmmse_refine": return method == 6
        case "cs_enabled": return !passing && !bayer4
        // gui_changed grays these out while capture sharpening is off, and
        // the center while there is no boost
        case "cs_radius", "cs_thrs", "cs_boost", "cs_iter":
          return !passing && !bayer4 && c.on("cs_enabled")
        case "cs_center": return !passing && !bayer4 && c.on("cs_enabled") && c.on("cs_boost")
        // no widget in gui_init
        case "moire_thrs", "moire_mix", "dng_gainmap": return false
        default: return true
        }
      },
      allows: { field, value, c in
        guard field == "demosaicing_method" else { return true }
        if c.image.contains(.xtrans) { return value & 1024 != 0 }
        if c.image.contains(.bayer4) { return [2, 3, 4].contains(value) }
        if c.image.contains(.bayer) { return value & 1024 == 0 && value != 7 }
        return value == 7
      }),

    // temperature.c: the preset is a menu of its own, the fourth channel
    // shows for four-color sensors only
    "temperature": Rule(visible: { field, c in
      let adapted = colorCalibrationAdapts(image: c.image, others: c.others)
      switch field {
      case "preset": return false
      case "red", "green", "blue": return !adapted
      case "various": return c.image.contains(.bayer4) && !adapted
      default: return true
      }
    }),

    // flip.c: rotation buttons, not a menu
    "flip": Rule(visible: { field, _ in field != "orientation" }),

    // colorin.c: profile menus built from the profile list
    "colorin": Rule(visible: { field, _ in !["blue_mapping", "output_rgb"].contains(field) }),

    // channelmixerrgb.c _update_illuminants(): the illuminant's own settings,
    // all of them hidden when adaptation is bypassed. the normalize flags
    // and the checker state have no widget
    "channelmixerrgb": Rule(visible: { field, c in
      let bypass = c.is("adaptation", 4)
      let illuminant = Int(c["illuminant"])
      switch field {
      case "illuminant": return !bypass
      // gui_update grays it out for the camera's own illuminants, which
      // force CAT16
      case "adaptation": return ![8, 9, 10, 11].contains(illuminant)
      case "temperature": return !bypass && [2, 6].contains(illuminant)
      case "illum_fluo": return !bypass && illuminant == 4
      case "illum_led": return !bypass && illuminant == 5
      case "x", "y": return !bypass && illuminant == 7
      case "checker_box_set": return false
      default: return !field.hasPrefix("normalize_")
      }
    }),

    // sigmoid.c gui_changed
    "sigmoid": Rule(visible: { field, c in
      switch field {
      case "hue_preservation", "base_primaries", "purity",
           "red_inset", "red_rotation", "green_inset", "green_rotation",
           "blue_inset", "blue_rotation":
        c.is("color_processing", 0)
      // only edits made before HDR output existed have it off
      case "white_target_from_output": !c.on("white_target_from_output")
      default: true
      }
    }),

    // filmicrgb.c gui_changed
    "filmicrgb": Rule(visible: { field, c in
      let reconstructing = c.on("enable_highlight_reconstruction")
      switch field {
      case "output_power": return !c.on("auto_hardness")
      case "preserve_color": return !c.is("version", 4)
      case "grey_point_source", "grey_point_target": return c.on("custom_grey")
      case "compensate_icc_black", "spline_version": return false
      // grayed out there: the reconstruction's balance while it is on. at
      // full bloom nothing is reconstructed, so structure against texture
      // makes no difference
      case "reconstruct_bloom_vs_details", "reconstruct_grey_vs_color": return reconstructing
      case "reconstruct_structure_vs_texture":
        return reconstructing && c["reconstruct_bloom_vs_details"] != -100
      default: return true
      }
    }),

    // agx.c _update_gui_visibility(): the primaries pages
    "agx": Rule(visible: { field, c in
      let primaries = !c.on("disable_primaries_adjustments")
      switch field {
      case "curve_gamma": return !c.on("auto_gamma")
      case "target_white_from_output": return !c.on("target_white_from_output")
      case "hdr_purity": return c.on("target_white_from_output")
      case "red_inset", "red_rotation", "green_inset", "green_rotation",
           "blue_inset", "blue_rotation":
        return primaries
      case "master_outset_ratio", "master_unrotation_ratio",
           "red_outset", "red_unrotation", "green_outset", "green_unrotation",
           "blue_outset", "blue_unrotation":
        return primaries && !c.on("completely_reverse_primaries")
      default: return true
      }
    }),

    // colorbalancergb.c gui_changed only repaints slider backgrounds: no rule

    // toneequal.c show_guiding_controls(). smoothing is set through a
    // log-scaled "curve smoothing" slider of its own, not as stored
    "toneequal": Rule(visible: { field, c in
      let details = Int(c["details"])
      switch field {
      case "blending", "feathering", "iterations", "quantization": return details != 0
      case "contrast_boost": return [2, 4].contains(details)
      case "smoothing": return false
      default: return true
      }
    }),

    // denoiseprofile.c gui_changed and gui_update: one box of settings per
    // mode, and the upgrade toggles only until they are on
    "denoiseprofile": Rule(
      visible: { field, c in
        let mode = Int(c["mode"])
        let auto = mode == 3 || mode == 4
        let wavelets = mode == 1 || mode == 4
        let newVST = c.on("use_new_vst")
        switch field {
        case "radius", "nbhood", "scattering": return mode == 0
        case "central_pixel_weight": return mode == 0 || mode == 3
        case "wavelet_color_mode": return newVST && wavelets
        case "overshooting": return auto
        case "shadows", "bias": return newVST && !auto
        case "use_new_vst": return !newVST
        case "fix_anscombe_and_nlmeans_norm": return !c.on("fix_anscombe_and_nlmeans_norm")
        // gui_update: whole EV steps of highlight preservation only
        case "compensate_hilite_pres": return c.image.contains(.wholeEVHighlightPreservation)
        default: return true
        }
      },
      // gui_init drops compute variance unless a preference, off by
      // default, asks for it
      allows: { field, value, _ in field != "mode" || value != 2 }),

    // lens.cc gui_changed: a stack page per method; focal length, aperture
    // and distance are lensfun lookup menus, and crop has no widget
    "lens": Rule(visible: { field, c in
      let method = Int(c["method"])
      let lensfun = method == 1, metadata = method == 0
      let mono = c.image.contains(.monochrome)
      let dng = c.image.contains(.dngLensCorrection)
      switch field {
      case "modify_flags": return method != 2
      case "target_geom", "scale", "inverse": return lensfun
      case "tca_override": return lensfun && !mono
      case "tca_r", "tca_b": return lensfun && !mono && c.on("tca_override")
      // a DNG offers the fine-tuning of the corrections it has, and none
      // for chromatic aberration, which its warp includes
      case "cor_dist_ft": return metadata && (!dng || c.image.contains(.dngWarp))
      case "cor_vig_ft": return metadata && (!dng || c.image.contains(.dngVignette))
      case "scale_md": return metadata
      // newer than the first embedded-metadata algorithm only
      case "cor_ca_r_ft", "cor_ca_b_ft": return metadata && !dng && c["md_version"] >= 1
      case "crop", "focal", "aperture", "distance", "scale_md_v1", "has_been_set": return false
      default: return true
      }
    }),

    // colorequal.c gui_changed: the guided filter's settings
    "colorequal": Rule(visible: { field, c in
      switch field {
      case "threshold", "contrast", "chroma_size", "param_size": c.on("use_filter")
      default: true
      }
    }),

    // ashift.c gui_changed and gui_init: the specific lens model's box.
    // orthocorr is never shown, and the crop box and lines are drawn on
    // the image
    "ashift": Rule(visible: { field, c in
      switch field {
      case "f_length", "crop_factor", "aspect": c.is("mode", 1)
      case "orthocorr", "cl", "cr", "ct", "cb", "last_drawn_lines_count": false
      default: true
      }
    }),

    // bilat.c gui_changed: sigma_r and sigma_s show in both modes, under
    // other names and ranges; midtone belongs to local laplacian
    "bilat": Rule(visible: { field, c in field != "midtone" || c.is("mode", 1) }),

    // blurs.c gui_changed: lens and motion each have their own shape
    "blurs": Rule(visible: { field, c in
      switch field {
      case "blades", "concavity", "rotation", "linearity": c.is("type", 0)
      case "angle", "curvature", "offset": c.is("type", 1)
      default: true
      }
    }),

    // cacorrect.c gui_update: dt_image_is_bayerRGB(), otherwise a message
    // in place of the settings
    "cacorrect": Rule(visible: { _, c in
      c.image.contains(.raw) && c.image.isDisjoint(with: [.xtrans, .bayer4, .monochrome])
    }),

    // hotpixels.c gui_update: raws and monochrome sRaws only
    "hotpixels": Rule(visible: { _, c in
      c.image.contains(.raw) || c.image.isSuperset(of: [.sraw, .monochrome])
    }),

    // colorharmonizer.c _update_visibility(): a rule turns around the
    // anchor, the custom rule has its own nodes
    "colorharmonizer": Rule(visible: { field, c in
      let custom = c.is("rule", 9)
      switch field {
      case "anchor_hue": return !custom
      case "num_custom_nodes": return custom
      default: return true
      }
    }),

    // profile_gamma.c gui_changed: a stack page per mode
    "profile_gamma": Rule(visible: { field, c in
      switch field {
      case "linear", "gamma": c.is("mode", 1)
      case "grey_point", "shadows_range", "dynamic_range", "security_factor": c.is("mode", 0)
      default: true
      }
    }),

    // overlay.c and watermark.c gui_changed: the scale's reference sides
    // for advanced options only. overlay's image is dropped onto it
    "overlay": Rule(visible: { field, c in
      switch field {
      case "scale_img", "scale_svg": c.is("scale_base", 4)
      case "imgid": false
      default: true
      }
    }),
    "watermark": Rule(visible: { field, c in
      !["scale_img", "scale_svg"].contains(field) || c.is("scale_base", 4)
    }),

    // retouch.c rt_show_hide_controls(): the settings of the blur and fill
    // tools. the wavelet scales are set on a bar of their own, and
    // max_heal_iter has no widget
    "retouch": Rule(
      visible: { field, c in
        switch field {
        case "blur_type", "blur_radius": c.is("algorithm", 3)
        case "fill_mode", "fill_brightness": c.is("algorithm", 4)
        case "num_scales", "curr_scale", "merge_from_scale", "max_heal_iter": false
        default: true
        }
      },
      // "unused" marks an empty shape slot, not a tool
      allows: { field, value, _ in field != "algorithm" || value != 0 }),

    // dither.c: palette is reserved, no widget
    "dither": Rule(visible: { field, _ in field != "palette" }),

    // lut3d.c: nb_keypoints records a compressed LUT, no widget.
    // _show_hide_colorspace(): the LUT's color space applies between the
    // input and output profiles; elsewhere it works in the pipe's
    "lut3d": Rule(visible: { field, c in
      switch field {
      case "nb_keypoints": return false
      case "colorspace":
        guard let pipe = c.pipe, let at = pipe.position(of: c.module),
              let colorin = pipe.position(ofFirst: "colorin"),
              let colorout = pipe.position(ofFirst: "colorout")
        else { return true }
        return colorin <= at && at <= colorout
      default: return true
      }
    }),

    // spektrafilm.c gui_init: film, paper and upsampling are menus built
    // from the data pack, which store hashes, and the pack and LUT hashes
    // are diagnostic. the paper menu's scan entry or a positive film sets
    // scan_film
    "spektrafilm": Rule(visible: { field, c in
      let printing = !c.on("scan_film")
      switch field {
      case "film_hash", "lut_hash", "paper_hash", "upsampling_hash", "pack_hash": return false
      // set from the paper menu, which is not here yet: shown while on,
      // as the way back to printing
      case "scan_film": return !printing
      // _toggle_sensitivity() and _update_print_sensitivity() gray out
      // each effect's settings while it is off, and the print stage's
      // while the film is scanned. the scan's black and white points, the
      // development times and the adaptation toggles also depend on the
      // stocks in the data pack, which is not read here
      case "scatter_amount", "scatter_scale", "halation_amount", "halation_scale":
        return c.on("halation_on")
      case "boost_range", "protect_ev": return c["boost_ev"] > 0
      case "grain_amount", "grain_granularity", "grain_uniformity", "grain_sublayer_scale",
           "grain_density_min", "grain_blur", "grain_dye_cloud", "grain_usm_sigma", "grain_usm_amount":
        return c.on("grain_on")
      case "diffusion_filter_family", "diffusion_strength", "diffusion_scale", "diffusion_warmth":
        return c.on("diffusion_on")
      case "print_diffusion_filter_family", "print_diffusion_strength", "print_diffusion_scale",
           "print_diffusion_warmth":
        return printing && c.on("print_diffusion_on")
      case "print_exposure_ev", "print_auto_exposure", "print_contrast", "print_gamma_r",
           "print_gamma_g", "print_gamma_b", "filter_m", "filter_y", "print_diffusion_on",
           "preflash_exposure", "preflash_m_shift", "preflash_y_shift", "glare_percent",
           "print_development_min":
        return printing
      case "scan_black_level": return c.on("scan_black_correction")
      case "scan_white_level": return c.on("scan_white_correction")
      default: return true
      }
    }),

    // vignette.c gui_changed: the ratio is set for you when automatic
    "vignette": Rule(visible: { field, c in field != "whratio" || !c.on("autoratio") }),

    // satcurvergb.c gui_changed: the guided filter works in darktable UCS
    // only, and its settings while it is on
    "satcurvergb": Rule(visible: { field, c in
      let available = c.is("formula", 1)
      switch field {
      case "use_guided_filter": return available
      case "gf_radius", "gf_feathering", "gf_protect_from", "gf_protect_to", "noise_protection":
        return available && c.on("use_guided_filter")
      default: return true
      }
    }),

    // borders.c gui_changed: the frame line needs a border to sit in and
    // the image placed inside it
    "borders": Rule(visible: { field, c in
      guard field == "frame_size" || field == "frame_offset" else { return true }
      return c["size"] > 0 && c["pos_h"] > 0 && c["pos_h"] < 1 && c["pos_v"] > 0 && c["pos_v"] < 1
    }),

    // display-referred modules from here on

    // colorreconstruction.c gui_changed and gui_update: the hue for hue
    // precedence, and nothing to do for monochromes
    "colorreconstruct": Rule(visible: { field, c in
      !c.image.contains(.monochrome) && (field != "hue" || c.is("precedence", 2))
    }),

    // levels.c gui_changed: manual levels are handles on the histogram,
    // the percentiles belong to the automatic page
    "levels": Rule(visible: { field, c in field == "mode" || c.is("mode", 1) }),

    // rgbcurve.c, rgblevels.c and tonecurve.c: color preservation for
    // linked RGB channels only. tonecurve's preset and unbound flags have
    // no widget
    "rgbcurve": Rule(visible: { field, c in field != "preserve_colors" || c.is("curve_autoscale", 0) }),
    "rgblevels": Rule(visible: { field, c in field != "preserve_colors" || c.is("autoscale", 0) }),
    "tonecurve": Rule(visible: { field, c in
      switch field {
      case "preserve_colors": c.is("tonecurve_autoscale_ab", 3)
      case "tonecurve_preset", "tonecurve_unbound_ab": false
      default: true
      }
    }),

    // basecurve.c gui_changed: the fusion settings while fusing
    "basecurve": Rule(visible: { field, c in
      !["exposure_stops", "exposure_bias"].contains(field) || c.on("exposure_fusion")
    }),

    // colorbalance.c set_visible_widgets(): no master box in the legacy
    // sRGB mode
    "colorbalance": Rule(visible: { field, c in
      !["saturation", "saturation_out", "grey", "contrast"].contains(field) || !c.is("mode", 2)
    }),
  ]
}

/// the order of the pipe's modules, for settings that depend on where a
/// module sits relative to another
public struct PipeOrder: Sendable, Hashable {
  private let positions: [String: Int]
  private let firsts: [String: Int]

  /// from the modules in pipe order, as the engine lists them
  public init(_ modules: [ModuleInfo]) {
    var positions: [String: Int] = [:], firsts: [String: Int] = [:]
    for (i, m) in modules.enumerated() {
      positions[m.id] = i
      if firsts[m.op] == nil { firsts[m.op] = i }
    }
    self.positions = positions
    self.firsts = firsts
  }

  /// a module instance's place, by its id
  func position(of id: String) -> Int? { positions[id] }
  /// the place of an operation's first instance, as
  /// dt_ioppr_get_iop_order() finds it given no instance
  func position(ofFirst op: String) -> Int? { firsts[op] }
}
