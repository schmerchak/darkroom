/// which of a module's settings apply, given its other settings and the
/// image. introspection describes each parameter but not how they depend
/// on each other; darktable's GTK modules hide and show their widgets in
/// gui_changed(). the rules below restate those, module by module, and
/// cite where each came from so they can be checked after an upstream merge.
/// where darktable grays a widget out (gtk_widget_set_sensitive) instead,
/// the rules hide it: the inspector shows what can be done at the moment.
/// the control that brings a hidden setting back always stays shown, and a
/// hidden setting says why, for View > Show Hidden Settings
public enum ParamRules {
  /// whether a setting is shown
  public enum Visibility: Sendable, Hashable, ExpressibleByBooleanLiteral {
    case shown
    /// it does not apply as things stand; the reason is a sentence
    case hidden(because: String)
    /// it has no control: darktable never shows it, or another control
    /// sets it
    case never

    /// true for shown, false for never: a rule that hides a setting for a
    /// reason says so with when(_:_:)
    public init(booleanLiteral value: Bool) { self = value ? .shown : .never }

    /// the first unmet condition is the reason
    static func && (lhs: Visibility, rhs: @autoclosure () -> Visibility) -> Visibility {
      lhs == .shown ? rhs() : lhs
    }
  }

  /// every field, in the module's order, with whether it is shown
  public static func fieldVisibility(of module: ModuleInfo, values: [String: Double],
                                     image: ImageTraits, pipe: PipeOrder? = nil,
                                     others: [String: [OtherModule]] = [:],
                                     film: SpektrafilmPack? = nil)
    -> [(field: ParamField, visibility: Visibility)] {
    let context = Context(values: values, image: image, pipe: pipe, module: module.id, others: others,
                          film: film)
    let rule = rules[module.op]
    return module.fields.map { field in
      // a menu of undescribed values only: darktable never shows it as one
      if field.kind == .choice, !field.options.contains(where: { !$0.legacy }) { return (field, .never) }
      return (field, rule?.visible(field.name, context) ?? .shown)
    }
  }

  /// a setting's name in the inspector: darktable's, in sentence case,
  /// unless darktable's only reads right under a heading of its own
  public static func label(of field: ParamField, op: String) -> String {
    labels["\(op).\(field.name)"] ?? DisplayText.sentence(field.label)
  }

  /// the same, given the module's values: some settings are shown under
  /// another name as they stand
  public static func label(of field: ParamField, op: String, values: [String: Double]) -> String {
    display(of: field, op: op, values: values)?.label ?? label(of: field, op: op)
  }

  /// how a number is shown where darktable shows it otherwise than its
  /// parameter describes it, given the module's values; nil for as described
  public static func display(of field: ParamField, op: String, values: [String: Double]) -> FieldDisplay? {
    switch op {
    case LocalContrast.op: LocalContrast.display(of: field.name, mode: values["mode"] ?? LocalContrast.laplacian)
    default: control(of: field, op: op) == nil ? FieldUnits.display(of: field, op: op, label: label(of: field, op: op), values: values) : nil
    }
  }

  /// what a number's slider spans and what can be typed into it, given
  /// the module's values
  public static func sliderRange(of field: ParamField, op: String, values: [String: Double]) -> SliderRange? {
    SliderRange.of(field, op: op, display: display(of: field, op: op, values: values))
  }

  /// a setting with a control of its own, instead of the one its kind
  /// calls for
  public enum Control: Sendable, Equatable {
    /// a hue on darktable's RYB wheel, in degrees (AnchorHue)
    case hue
    /// one of nine points (Placement)
    case placement
  }

  public static func control(of field: ParamField, op: String) -> Control? {
    if op == AnchorHue.op, field.name == AnchorHue.field { return .hue }
    if Placement.fields.contains("\(op).\(field.name)") { return .placement }
    return nil
  }

  private static let labels = [
    // "enabled", under demosaic.c's "capture sharpen controls" (gui_init)
    "demosaic.cs_enabled": "Capture sharpening",
  ]

  /// the settings in the order to show them: the module's, except that a
  /// switch comes before the settings it reveals
  public static func ordered<T>(_ items: [T], op: String, name: (T) -> String) -> [T] {
    var items = items
    for (moved, before) in leading[op] ?? [] {
      guard let from = items.firstIndex(where: { name($0) == moved }) else { continue }
      let item = items.remove(at: from)
      let to = items.firstIndex { name($0) == before } ?? from
      items.insert(item, at: to)
    }
    return items
  }

  /// per module, a setting and the one to show it before: a switch
  /// before the first setting it reveals. params list cs_enabled after the
  /// settings it gates
  private static let leading: [String: [(String, String)]] = [
    "demosaic": [("cs_enabled", "cs_radius")],
    // bilat.c gui_init: detail, the main setting, right under the mode
    "bilat": [("detail", "sigma_r")],
  ]

  /// the fields to show, in the module's order
  public static func visibleFields(of module: ModuleInfo, values: [String: Double],
                                   image: ImageTraits, pipe: PipeOrder? = nil,
                                   others: [String: [OtherModule]] = [:],
                                   film: SpektrafilmPack? = nil) -> [ParamField] {
    fieldVisibility(of: module, values: values, image: image, pipe: pipe, others: others, film: film)
      .filter { $0.visibility == .shown }.map(\.field)
  }

  /// whether a menu offers one of its choices
  public enum Offer: Sendable, Hashable {
    case offered
    /// another setting would make it apply: listed grayed out, with a help
    /// tag naming the setting to change (the HIG's unavailable menu item)
    case unavailable(because: String)
    /// it can never apply to this image: left out, and listed grayed out
    /// with the reason under View > Show Hidden Settings
    case hidden(because: String)
    /// not a choice at all
    case never
  }

  /// a menu's choice and whether it is offered
  public struct MenuChoice: Sendable, Hashable {
    public let option: ParamField.Option
    public let offer: Offer
  }

  /// how a module's rules offer one value of a menu, given the module's
  /// values and the image
  public static func offer(of value: Int, field: String, op: String, values: [String: Double],
                           image: ImageTraits, pipe: PipeOrder? = nil,
                           others: [String: [OtherModule]] = [:]) -> Offer {
    let context = Context(values: values, image: image, pipe: pipe, module: op, others: others)
    return rules[op]?.offers?(field, value, context) ?? .offered
  }

  /// the choices a menu lists: described ones the rules offer or would
  /// offer once another setting changes, those that never apply to the
  /// image when hidden settings are shown, and the current value even if
  /// it is none of these, as darktable keeps it
  public static func choices(of field: ParamField, in module: ModuleInfo,
                             values: [String: Double], image: ImageTraits,
                             pipe: PipeOrder? = nil,
                             others: [String: [OtherModule]] = [:],
                             showHidden: Bool = false) -> [MenuChoice] {
    let context = Context(values: values, image: image, pipe: pipe, module: module.id, others: others)
    let current = (values[field.name] ?? field.value).integer()
    let offers = rules[module.op]?.offers
    return field.options.compactMap { option in
      if option.value == current { return MenuChoice(option: option, offer: .offered) }
      if option.legacy { return nil }
      let offer = offers?(field.name, option.value, context) ?? .offered
      switch offer {
      case .offered, .unavailable: return MenuChoice(option: option, offer: offer)
      case .hidden: return showHidden ? MenuChoice(option: option, offer: offer) : nil
      case .never: return nil
      }
    }
  }

  /// the choices a menu lists while hidden settings are not shown
  public static func options(of field: ParamField, in module: ModuleInfo,
                             values: [String: Double], image: ImageTraits,
                             pipe: PipeOrder? = nil,
                             others: [String: [OtherModule]] = [:]) -> [ParamField.Option] {
    choices(of: field, in: module, values: values, image: image, pipe: pipe, others: others).map(\.option)
  }

  /// white balance's camera presets while color calibration adapts: it
  /// then sets the white balance (temperature.c _update_controls_lock()),
  /// and the presets wait for it to stop
  public static func cameraPresetOffer(image: ImageTraits, others: [String: [OtherModule]]) -> Offer {
    guard colorCalibrationAdapts(image: image, others: others) else { return .offered }
    // the camera's illuminant forces CAT16 (channelmixerrgb.c gui_update):
    // adaptation none does not stop it there
    let camera = (others["channelmixerrgb"] ?? []).contains { $0.enabled && ($0.values["illuminant"] ?? 0).integer() == 10 }
    return .unavailable(because: camera
      ? "Color calibration sets the white balance. Turn it off, or choose another illuminant in it, to use a camera preset."
      : "Color calibration sets the white balance. Turn it off, or set its adaptation to none, to use a camera preset.")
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

  public static let colorCalibrationSetsWhiteBalance = "Color calibration sets the white balance."

  /// a line saying where settings another module took over are set, so
  /// hiding them does not lose them
  public static func note(of module: ModuleInfo, image: ImageTraits,
                          others: [String: [OtherModule]]) -> String? {
    switch module.op {
    case "temperature" where colorCalibrationAdapts(image: image, others: others):
      colorCalibrationSetsWhiteBalance
    default: nil
    }
  }

  // develop.c dt_dev_cat_overrides_wb(): an enabled color calibration
  // adapts to an illuminant of its own (channelmixerrgb.c _applies_cat()
  // and _cat_proxy_source()). white balance's coefficients are then a
  // fixed camera reference, and temperature.c _update_controls_lock()
  // grays them out
  public static func colorCalibrationAdapts(image: ImageTraits, others: [String: [OtherModule]]) -> Bool {
    guard !image.contains(.monochrome) else { return false }
    return (others["channelmixerrgb"] ?? []).contains { m in
      let illuminant = (m.values["illuminant"] ?? 0).integer()
      let forced = illuminant == 10 || illuminant == 11
      let applies = m.enabled && !(illuminant == 0 || ((m.values["adaptation"] ?? 0).integer() == 4 && !forced))
      return applies && illuminant != 11
    }
  }

  // develop.c dt_dev_cat_is_active(): an enabled color calibration adapts
  // at all, to its own illuminant or white balance's
  // (channelmixerrgb.c _applies_cat())
  public static func colorCalibrationIsActive(image: ImageTraits, others: [String: [OtherModule]]) -> Bool {
    guard !image.contains(.monochrome) else { return false }
    return (others["channelmixerrgb"] ?? []).contains { m in
      let illuminant = (m.values["illuminant"] ?? 0).integer()
      let forced = illuminant == 10 || illuminant == 11
      return m.enabled && !(illuminant == 0 || ((m.values["adaptation"] ?? 0).integer() == 4 && !forced))
    }
  }

  /// spektrafilm's settings. the film and paper menus, the development
  /// times and the format menu are hand-made controls built from the data
  /// pack; they set the stock hashes, scan_film, the development times and
  /// the frame size, and the pack and table hashes are diagnostic. gui_init
  /// collapses the module to its data-pack row while no pack renders
  /// (spektrafilm.c _update_data_row())
  static func spektrafilm(_ field: String, _ values: [String: Double], pack: SpektrafilmPack?) -> Visibility {
    func on(_ name: String) -> Bool { (values[name] ?? 0) != 0 }
    switch field {
    case "film_hash", "lut_hash", "paper_hash", "upsampling_hash", "pack_hash", "scan_film",
         "development_min", "print_development_min", "film_format_mm":
      return false
    default: break
    }
    if let pack, !pack.usable { return .hidden(because: "Needs the film data.") }
    let printing = when(!on("scan_film"), "Doesn't apply while the film is scanned.")
    // _update_print_sensitivity(): the black and white points are fitted
    // to a scan of slide film and to a print on negative paper, whose
    // ends come from something else than the medium shown. unknown
    // stocks, before the pack is read, count as fitted
    let fitted: Visibility = {
      guard let pack else { return .shown }
      let fits = on("scan_film") ? pack.film(values)?.positive ?? false
                                 : pack.paper(values).map { !$0.positive } ?? false
      return when(fits, "Applies to slide film and to prints.")
    }()
    // _toggle_sensitivity() and _update_print_sensitivity() gray out
    // each effect's settings while it is off, and the print stage's while
    // the film is scanned. the adaptation toggles depend on a spectral
    // table choice that is not offered, so they stay
    switch field {
    case "scatter_amount", "scatter_scale", "halation_amount", "halation_scale":
      return when(on("halation_on"), "Applies when halation and scatter are on.")
    case "boost_range", "protect_ev": return when((values["boost_ev"] ?? 0) > 0, "Applies when highlight boost is above zero.")
    case "grain_amount", "grain_granularity", "grain_uniformity", "grain_sublayer_scale",
         "grain_density_min", "grain_blur", "grain_dye_cloud", "grain_usm_sigma", "grain_usm_amount":
      return when(on("grain_on"), "Applies when grain is on.")
    case "diffusion_filter_family", "diffusion_strength", "diffusion_scale", "diffusion_warmth":
      return when(on("diffusion_on"), "Applies when the diffusion filter is on.")
    case "print_diffusion_filter_family", "print_diffusion_strength", "print_diffusion_scale",
         "print_diffusion_warmth":
      return printing && when(on("print_diffusion_on"), "Applies when print diffusion is on.")
    case "print_exposure_ev", "print_auto_exposure", "print_contrast", "print_gamma_r",
         "print_gamma_g", "print_gamma_b", "filter_m", "filter_y", "print_diffusion_on",
         "preflash_exposure", "preflash_m_shift", "preflash_y_shift", "glare_percent":
      return printing
    case "scan_black_correction", "scan_white_correction": return fitted
    case "scan_black_level":
      return fitted && when(on("scan_black_correction"), "Applies when black point correction is on.")
    case "scan_white_level":
      return fitted && when(on("scan_white_correction"), "Applies when white point correction is on.")
    default: return true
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
    /// spektrafilm's data pack, nil until it is read
    var film: SpektrafilmPack? = nil
    subscript(_ name: String) -> Double { values[name] ?? 0 }
    func on(_ name: String) -> Bool { self[name] != 0 }
    func `is`(_ name: String, _ value: Int) -> Bool { self[name].integer() == value }
  }

  struct Rule: Sendable {
    var visible: @Sendable (String, Context) -> Visibility = { _, _ in .shown }
    /// how a menu offers each of its values; nil offers them all
    var offers: (@Sendable (String, Int, Context) -> Offer)? = nil
  }

  /// shown if the condition holds, hidden for the reason otherwise
  static func when(_ condition: Bool, _ reason: @autoclosure () -> String) -> Visibility {
    condition ? .shown : .hidden(because: reason())
  }

  static let rules: [String: Rule] = [
    // exposure.c gui_changed: a stack shows the manual or the deflicker page.
    // gui_update: highlight preservation for cameras that used it
    "exposure": Rule(
      visible: { field, c in
        let manual = when(c.is("mode", 0), "Applies in manual mode.")
        switch field {
        case "exposure", "compensate_exposure_bias": return manual
        case "compensate_hilite_pres":
          return manual && when(c.image.contains(.highlightPreservation),
                                "Needs a raw file whose camera protected the highlights.")
        case "deflicker_percentile", "deflicker_target_level":
          return when(c.is("mode", 1), "Applies in automatic mode.")
        // gui_update: deflicker measures a raw's integer histogram. an edit
        // already in automatic mode keeps the menu, as the way back
        case "mode":
          return when(c.image.contains(.integerRaw) || !c.is("mode", 0),
                      "Automatic mode needs a raw file it can measure.")
        default: return true
        }
      }),

    // highlights.c gui_changed
    "highlights": Rule(
      visible: { field, c in
        let laplacian = c.image.contains(.bayer) && c.is("mode", 3)
        let segmentation = c.is("mode", 4)
        let recovery = segmentation && !c.is("recovery", 0)
        let segmented = when(segmentation, "Applies with the segmentation based method.")
        switch field {
        case "noise_level":
          return when(laplacian || recovery,
                      "Applies with guided laplacians, or with segmentation while rebuilding.")
        case "iterations", "scales", "solid_color":
          return when(laplacian, "Applies with the guided laplacians method.")
        case "candidating", "combine", "recovery": return segmented
        case "strength": return segmented && when(recovery, "Applies when rebuild is on.")
        default: return true
        }
      },
      // reload_defaults builds the menu for the sensor (highlights.c:
      // 1313-1338): clip only for non-raws and four-color sensors, inpaint
      // opposed and clip for sraws, and with a color filter array LCh and
      // segmentation too, plus guided laplacians on Bayer sensors. the
      // sensor is the image's, so no setting brings the others back.
      // reconstruct color is in no menu; it stays for old edits
      offers: { field, value, c in
        guard field == "mode" else { return .offered }
        if value == 2 { return .never }
        let offered: Set<Int>, reason: String
        if c.image.isDisjoint(with: [.raw, .sraw]) {
          (offered, reason) = ([0], "Needs a raw file.")
        } else if c.image.contains(.bayer4) {
          (offered, reason) = ([0], "Doesn't apply to four-color sensors.")
        } else if c.image.isDisjoint(with: [.bayer, .xtrans]) {
          (offered, reason) = ([5, 0], "Needs a sensor with a color filter array.")
        } else if c.image.contains(.xtrans) {
          (offered, reason) = ([5, 1, 0, 4], "Needs a Bayer sensor.")
        } else {
          (offered, reason) = ([5, 1, 0, 4, 3], "Doesn't apply to this sensor.")
        }
        return offered.contains(value) ? .offered : .hidden(because: reason)
      }),

    // rawprepare.c gui_update: the flat field from DNG gain maps it can
    // apply. the black levels are an array, without a control here
    "rawprepare": Rule(visible: { field, c in
      field != "flat_field" ? true : when(c.image.contains(.dngGainMap), "Needs a DNG with a gain map.")
    }),

    // demosaic.c gui_changed and gui_init, which splits one method menu
    // into one per sensor type
    "demosaic": Rule(
      visible: { field, c in
        let method = c["demosaicing_method"].integer()
        let bayer = c.image.contains(.bayer), bayer4 = c.image.contains(.bayer4)
        let mono = c.image.contains(.monochrome) && c.image.contains(.sraw)
        let passing = [3, 4, 1027, 1029].contains(method)
        let dual = (method ?? 0) & 2048 != 0 && !bayer4 && !mono
        let needsBayer = when(bayer, "Needs a Bayer sensor.")
        let notFourColor = when(!bayer4, "Doesn't apply to four-color sensors.")
        let notPassing = when(!passing, "Doesn't apply to the passthrough and photosite methods.")
        let sharpening = notFourColor && notPassing
        let sharpeningOn = sharpening && when(c.on("cs_enabled"), "Applies when capture sharpening is on.")
        switch field {
        case "median_thrs": return needsBayer && when(method == 0, "Applies with the PPG method.")
        case "green_eq": return needsBayer && notPassing
        case "color_smoothing":
          return when(!mono, "Doesn't apply to monochrome images.") && notFourColor && notPassing
            && when(!dual, "Doesn't apply to the dual methods.")
        case "dual_thrs": return when(dual, "Applies with the dual methods.")
        case "lmmse_refine": return when(method == 6, "Applies with the LMMSE method.")
        case "cs_enabled": return sharpening
        // gui_changed grays these out while capture sharpening is off, and
        // the center while there is no boost
        case "cs_radius", "cs_thrs", "cs_boost", "cs_iter": return sharpeningOn
        case "cs_center": return sharpeningOn && when(c.on("cs_boost"), "Applies when corner boost is on.")
        // no widget in gui_init
        case "moire_thrs", "moire_mix", "dng_gainmap": return false
        default: return true
        }
      },
      // gui_init gives each sensor type a menu of its own (demosaic.c:
      // 2129-2149), and gui_update shows the image's. the sensor is the image's, so the others never
      // apply
      offers: { field, value, c in
        guard field == "demosaicing_method" else { return .offered }
        let xtrans = value & 1024 != 0, mono = value == 7
        let applies: Bool
        if c.image.contains(.xtrans) { applies = xtrans }
        else if c.image.contains(.bayer4) { applies = [2, 3, 4].contains(value) }
        else if c.image.contains(.bayer) { applies = !xtrans && !mono }
        else { applies = mono }
        if applies { return .offered }
        if xtrans { return .hidden(because: "Needs an X-Trans sensor.") }
        if mono { return .hidden(because: "Needs a monochrome sensor.") }
        if c.image.contains(.bayer4) { return .hidden(because: "Doesn't apply to four-color sensors.") }
        return .hidden(because: "Needs a Bayer sensor.")
      }),

    // temperature.c: the mode and the multipliers have controls of their
    // own (WhiteBalanceControls), which hide what color calibration takes
    // over. gui_update shows the color calibration checkbox in the modes
    // that apply the multipliers, not in camera reference
    "temperature": Rule(visible: { field, c in
      switch field {
      case "preset", "red", "green", "blue", "various": return false
      case "late_correction":
        return when(c["preset"].integer() != WhiteBalance.Stored.daylight, "Doesn't apply to the camera reference.")
      default: return true
      }
    }),

    // flip.c: rotation buttons, not a menu
    "flip": Rule(visible: { field, _ in Visibility(booleanLiteral: field != "orientation") }),

    // colorin.c: the profiles have menus of their own (ProfilePicker), the
    // blue mapping and Lab output flags no control
    "colorin": Rule(visible: { field, _ in
      Visibility(booleanLiteral: !["blue_mapping", "output_rgb"].contains(field))
    }),

    // channelmixerrgb.c _update_illuminants(): the illuminant's own settings,
    // all of them hidden when adaptation is bypassed. the normalize flags
    // and the checker state have no widget
    "channelmixerrgb": Rule(visible: { field, c in
      let adapting = when(!c.is("adaptation", 4), "Doesn't apply while adaptation is none.")
      let illuminant = c["illuminant"].integer()
      switch field {
      case "illuminant": return adapting
      // gui_update grays it out for the camera's own illuminants, which
      // force CAT16
      case "adaptation":
        return when(![8, 9, 10, 11].contains(illuminant), "The camera's illuminant sets it to CAT16.")
      case "temperature":
        return adapting && when([2, 6].contains(illuminant), "Applies to daylight and Planckian illuminants.")
      case "illum_fluo": return adapting && when(illuminant == 4, "Applies to fluorescent illuminants.")
      case "illum_led": return adapting && when(illuminant == 5, "Applies to LED illuminants.")
      case "x", "y": return adapting && when(illuminant == 7, "Applies to a custom illuminant.")
      case "checker_box_set": return false
      default: return Visibility(booleanLiteral: !field.hasPrefix("normalize_"))
      }
    }),

    // sigmoid.c gui_changed
    "sigmoid": Rule(visible: { field, c in
      switch field {
      case "hue_preservation", "base_primaries", "purity",
           "red_inset", "red_rotation", "green_inset", "green_rotation",
           "blue_inset", "blue_rotation":
        when(c.is("color_processing", 0), "Applies with per channel color processing.")
      // only edits made before HDR output existed have it off
      case "white_target_from_output":
        when(!c.on("white_target_from_output"), "Always on since HDR output; only older edits turn it off.")
      default: true
      }
    }),

    // filmicrgb.c gui_changed
    "filmicrgb": Rule(visible: { field, c in
      let reconstructing = when(c.on("enable_highlight_reconstruction"),
                                "Applies when highlight reconstruction is on.")
      switch field {
      case "output_power": return when(!c.on("auto_hardness"), "Set automatically while auto adjust hardness is on.")
      case "preserve_color": return when(!c.is("version", 4), "Color science v7 always preserves chrominance.")
      case "grey_point_source", "grey_point_target":
        return when(c.on("custom_grey"), "Applies when custom middle-gray values are on.")
      case "compensate_icc_black", "spline_version": return false
      // grayed out there: the reconstruction's balance while it is on. at
      // full bloom nothing is reconstructed, so structure against texture
      // makes no difference
      case "reconstruct_bloom_vs_details", "reconstruct_grey_vs_color": return reconstructing
      case "reconstruct_structure_vs_texture":
        return reconstructing
          && when(c["reconstruct_bloom_vs_details"] != -100, "Doesn't apply at full bloom.")
      default: return true
      }
    }),

    // agx.c _update_gui_visibility(): the primaries pages
    "agx": Rule(visible: { field, c in
      let primaries = when(!c.on("disable_primaries_adjustments"),
                           "Doesn't apply while primaries adjustments are disabled.")
      switch field {
      case "curve_gamma": return when(!c.on("auto_gamma"), "Set automatically while the pivot is kept on the diagonal.")
      case "target_white_from_output":
        return when(!c.on("target_white_from_output"), "Always on since HDR output; only older edits turn it off.")
      case "hdr_purity": return when(c.on("target_white_from_output"), "Applies when follow output peak is on.")
      case "red_inset", "red_rotation", "green_inset", "green_rotation",
           "blue_inset", "blue_rotation":
        return primaries
      case "master_outset_ratio", "master_unrotation_ratio",
           "red_outset", "red_unrotation", "green_outset", "green_unrotation",
           "blue_outset", "blue_unrotation":
        return primaries && when(!c.on("completely_reverse_primaries"), "Doesn't apply while reverse all is on.")
      default: return true
      }
    }),

    // colorbalancergb.c gui_changed only repaints slider backgrounds: no rule

    // toneequal.c show_guiding_controls(). smoothing is set through a
    // log-scaled "curve smoothing" slider of its own, not as stored
    "toneequal": Rule(visible: { field, c in
      let details = c["details"].integer()
      switch field {
      case "blending", "feathering", "iterations", "quantization":
        return when(details != 0, "Applies when preserve details uses a filter.")
      case "contrast_boost":
        return when([2, 4].contains(details), "Applies with the guided filter and EIGF, not averaged.")
      case "smoothing": return false
      default: return true
      }
    }),

    // denoiseprofile.c gui_changed and gui_update: one box of settings per
    // mode, and the upgrade toggles only until they are on
    "denoiseprofile": Rule(
      visible: { field, c in
        let mode = c["mode"].integer()
        let auto = mode == 3 || mode == 4
        let wavelets = mode == 1 || mode == 4
        let upgraded = when(c.on("use_new_vst"), "Applies with the upgraded profiled transform.")
        switch field {
        case "radius", "nbhood", "scattering": return when(mode == 0, "Applies in non-local means mode.")
        case "central_pixel_weight": return when(mode == 0 || mode == 3, "Applies in the non-local means modes.")
        case "wavelet_color_mode": return when(wavelets, "Applies in the wavelets modes.") && upgraded
        case "overshooting": return when(auto, "Applies in the auto modes.")
        case "shadows", "bias": return when(!auto, "Set automatically in the auto modes.") && upgraded
        case "use_new_vst": return when(!c.on("use_new_vst"), "Already upgraded.")
        case "fix_anscombe_and_nlmeans_norm": return when(!c.on("fix_anscombe_and_nlmeans_norm"), "Already fixed.")
        // gui_update: whole EV steps of highlight preservation only
        case "compensate_hilite_pres":
          return when(c.image.contains(.wholeEVHighlightPreservation),
                      "Needs a raw file whose camera protected the highlights by whole EV steps.")
        default: return true
        }
      },
      // gui_init drops compute variance unless a preference, off by
      // default, asks for it (denoiseprofile.c:3744-3748). a diagnostic,
      // and no setting here brings it back
      offers: { field, value, _ in
        field == "mode" && value == 2
          ? .hidden(because: "A diagnostic mode, which darktable offers only when a preference asks for it.")
          : .offered
      }),

    // lens.cc gui_changed: a stack page per method; focal length, aperture
    // and distance are lensfun lookup menus, and crop has no widget
    "lens": Rule(visible: { field, c in
      let method = c["method"].integer()
      let lensfun = when(method == 1, "Applies with the Lensfun database.")
      let metadata = when(method == 0, "Applies with embedded metadata.")
      let color = when(!c.image.contains(.monochrome), "Doesn't apply to monochrome images.")
      let dng = c.image.contains(.dngLensCorrection)
      switch field {
      case "modify_flags": return when(method != 2, "Doesn't apply to manual vignetting only.")
      case "target_geom", "scale", "inverse": return lensfun
      case "tca_override": return lensfun && color
      case "tca_r", "tca_b": return lensfun && color && when(c.on("tca_override"), "Applies when TCA override is on.")
      // a DNG offers the fine-tuning of the corrections it has, and none
      // for chromatic aberration, which its warp includes
      case "cor_dist_ft":
        return metadata && when(!dng || c.image.contains(.dngWarp), "This DNG has no distortion correction.")
      case "cor_vig_ft":
        return metadata && when(!dng || c.image.contains(.dngVignette), "This DNG has no vignetting correction.")
      case "scale_md": return metadata
      // newer than the first embedded-metadata algorithm only
      case "cor_ca_r_ft", "cor_ca_b_ft":
        return metadata && when(!dng, "A DNG corrects TCA as part of distortion.")
          && when(c["md_version"] >= 1, "Needs the newer embedded metadata algorithm.")
      case "crop", "focal", "aperture", "distance", "scale_md_v1", "has_been_set": return false
      default: return true
      }
    }),

    // colorequal.c gui_changed: the guided filter's settings
    "colorequal": Rule(visible: { field, c in
      switch field {
      case "threshold", "contrast", "chroma_size", "param_size":
        when(c.on("use_filter"), "Applies when use guided filter is on.")
      default: true
      }
    }),

    // ashift.c gui_changed and gui_init: the specific lens model's box.
    // orthocorr is never shown, and the crop box and lines are drawn on
    // the image
    "ashift": Rule(visible: { field, c in
      switch field {
      case "f_length", "crop_factor", "aspect": when(c.is("mode", 1), "Applies with the specific lens model.")
      case "orthocorr", "cl", "cr", "ct", "cb", "last_drawn_lines_count": false
      default: true
      }
    }),

    // bilat.c gui_changed: sigma_r and sigma_s show in both modes, under
    // other names and ranges; midtone belongs to local laplacian
    "bilat": Rule(visible: { field, c in
      field != "midtone" ? true : when(c.is("mode", 1), "Applies with the local laplacian filter.")
    }),

    // blurs.c gui_changed: lens and motion each have their own shape
    "blurs": Rule(visible: { field, c in
      switch field {
      case "blades", "concavity", "rotation", "linearity": when(c.is("type", 0), "Applies to lens blur.")
      case "angle", "curvature", "offset": when(c.is("type", 1), "Applies to motion blur.")
      default: true
      }
    }),

    // cacorrect.c gui_update: dt_image_is_bayerRGB(), otherwise a message
    // in place of the settings
    "cacorrect": Rule(visible: { _, c in
      when(c.image.contains(.raw), "Needs a raw file.")
        && when(c.image.isDisjoint(with: [.xtrans, .bayer4, .monochrome]), "Needs a color Bayer sensor.")
    }),

    // hotpixels.c gui_update: raws and monochrome sRaws only
    "hotpixels": Rule(visible: { _, c in
      when(c.image.contains(.raw) || c.image.isSuperset(of: [.sraw, .monochrome]), "Needs a raw file.")
    }),

    // colorharmonizer.c _update_visibility(): a rule turns around the
    // anchor, the custom rule has its own nodes
    "colorharmonizer": Rule(visible: { field, c in
      let custom = c.is("rule", 9)
      switch field {
      case "anchor_hue": return when(!custom, "Doesn't apply to the custom rule.")
      case "num_custom_nodes": return when(custom, "Applies to the custom rule.")
      default: return true
      }
    }),

    // profile_gamma.c gui_changed: a stack page per mode
    "profile_gamma": Rule(visible: { field, c in
      switch field {
      case "linear", "gamma": when(c.is("mode", 1), "Applies in gamma mode.")
      case "grey_point", "shadows_range", "dynamic_range", "security_factor":
        when(c.is("mode", 0), "Applies in logarithmic mode.")
      default: true
      }
    }),

    // overlay.c and watermark.c gui_changed: the scale's reference sides
    // for advanced options only. overlay's image is dropped onto it
    "overlay": Rule(visible: { field, c in
      switch field {
      case "scale_img", "scale_svg": when(c.is("scale_base", 4), "Applies when scale on is advanced options.")
      case "imgid": false
      default: true
      }
    }),
    "watermark": Rule(visible: { field, c in
      !["scale_img", "scale_svg"].contains(field)
        ? true : when(c.is("scale_base", 4), "Applies when scale on is advanced options.")
    }),

    // retouch.c rt_show_hide_controls(): the settings of the blur and fill
    // tools. the wavelet scales are set on a bar of their own, and
    // max_heal_iter has no widget
    "retouch": Rule(
      visible: { field, c in
        switch field {
        case "blur_type", "blur_radius": when(c.is("algorithm", 3), "Applies to the blur tool.")
        case "fill_mode", "fill_brightness": when(c.is("algorithm", 4), "Applies to the fill tool.")
        case "num_scales", "curr_scale", "merge_from_scale", "max_heal_iter": false
        default: true
        }
      },
      // "unused" marks an empty shape slot, not a tool
      offers: { field, value, _ in field == "algorithm" && value == 0 ? .never : .offered }),

    // dither.c: palette is reserved, no widget
    "dither": Rule(visible: { field, _ in Visibility(booleanLiteral: field != "palette") }),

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
        return when(colorin <= at && at <= colorout,
                    "Applies when the LUT sits between the input and output color profiles.")
      default: return true
      }
    }),

    "spektrafilm": Rule(visible: { field, c in spektrafilm(field, c.values, pack: c.film) }),

    // negadoctor's settings are all laid out by hand (NegadoctorControls),
    // with its per-channel arrays, which have no generated control
    "negadoctor": Rule(visible: { _, _ in false }),

    // crop's aspect is a menu and a portrait/landscape switch of its own
    // (CropAspectControls), as darktable's is one combobox (crop.c gui_init)
    "crop": Rule(visible: { field, _ in ["ratio_d", "ratio_n"].contains(field) ? .never : .shown }),

    // vignette.c gui_changed: the ratio is set for you when automatic
    "vignette": Rule(visible: { field, c in
      field != "whratio" ? true : when(!c.on("autoratio"), "Set automatically while automatic ratio is on.")
    }),

    // satcurvergb.c gui_changed: the guided filter works in darktable UCS
    // only, and its settings while it is on
    "satcurvergb": Rule(visible: { field, c in
      let available = when(c.is("formula", 1), "Applies with the darktable UCS saturation formula.")
      switch field {
      case "use_guided_filter": return available
      case "gf_radius", "gf_feathering", "gf_protect_from", "gf_protect_to", "noise_protection":
        return available && when(c.on("use_guided_filter"), "Applies when use guided filter is on.")
      default: return true
      }
    }),

    // borders.c gui_changed: the frame line needs a border to sit in and
    // the image placed inside it
    "borders": Rule(visible: { field, c in
      guard field == "frame_size" || field == "frame_offset" else { return true }
      return when(c["size"] > 0, "Applies when there is a border.")
        && when(c["pos_h"] > 0 && c["pos_h"] < 1 && c["pos_v"] > 0 && c["pos_v"] < 1,
                "Applies when the image doesn't touch the border's edge.")
    }),

    // display-referred modules from here on

    // colorreconstruction.c gui_changed and gui_update: the hue for hue
    // precedence, and nothing to do for monochromes
    "colorreconstruct": Rule(visible: { field, c in
      when(!c.image.contains(.monochrome), "Doesn't apply to monochrome images.")
        && (field != "hue" ? true : when(c.is("precedence", 2), "Applies with hue precedence."))
    }),

    // levels.c gui_changed: manual levels are handles on the histogram,
    // the percentiles belong to the automatic page
    "levels": Rule(visible: { field, c in
      field == "mode" ? true : when(c.is("mode", 1), "Applies in automatic mode.")
    }),

    // rgbcurve.c, rgblevels.c and tonecurve.c: color preservation for
    // linked RGB channels only. tonecurve's preset and unbound flags have
    // no widget. the curves' modes, and rgb curve's middle gray, are in
    // their curve editor (CurveControls), which sets what goes with them
    "rgbcurve": Rule(visible: { field, c in
      switch field {
      case "preserve_colors": when(c.is("curve_autoscale", 0), "Applies with linked RGB channels.")
      case "curve_autoscale", "compensate_middle_grey": false
      default: true
      }
    }),
    "rgblevels": Rule(visible: { field, c in
      field != "preserve_colors" ? true : when(c.is("autoscale", 0), "Applies with linked RGB channels.")
    }),
    "tonecurve": Rule(visible: { field, c in
      switch field {
      case "preserve_colors": when(c.is("tonecurve_autoscale_ab", 3), "Applies with linked RGB channels.")
      case "tonecurve_preset", "tonecurve_unbound_ab", "tonecurve_autoscale_ab": false
      default: true
      }
    }),

    // basecurve.c gui_changed: the fusion settings while fusing
    "basecurve": Rule(visible: { field, c in
      !["exposure_stops", "exposure_bias"].contains(field)
        ? true : when(c.on("exposure_fusion"), "Applies when fusion is on.")
    }),

    // colorbalance.c set_visible_widgets(): no master box in the legacy
    // sRGB mode
    "colorbalance": Rule(visible: { field, c in
      !["saturation", "saturation_out", "grey", "contrast"].contains(field)
        ? true : when(!c.is("mode", 2), "Doesn't apply in the sRGB mode.")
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
