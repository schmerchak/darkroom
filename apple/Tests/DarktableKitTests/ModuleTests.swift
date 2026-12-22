import Foundation
import Testing
@testable import DarktableKit

@Suite(.serialized) @MainActor
struct ModuleTests {
  func session() throws -> EditSession {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 400, height: 300)
    return s
  }

  @Test func modulesComeInPipelineOrder() throws {
    let modules = try session().modules()
    let ops = modules.map(\.op)
    let raw = try #require(ops.firstIndex(of: "rawprepare"))
    let exposure = try #require(ops.firstIndex(of: "exposure"))
    let colorout = try #require(ops.firstIndex(of: "colorout"))
    #expect(raw < exposure && exposure < colorout)
    // one entry per module instance
    #expect(Set(ops).count == ops.count)
  }

  @Test func exposureDescribesItsParameters() throws {
    let exposure = try #require(try session().modules().first { $0.op == "exposure" })
    #expect(exposure.name == "exposure")
    #expect(exposure.enabled)
    #expect(!exposure.hidden)

    let ev = try #require(exposure.fields.first { $0.name == "exposure" })
    #expect(ev.kind == .float && ev.min == -18 && ev.max == 18)
    // the default this image gets, as darktable's reset restores it, not
    // the parameter's: exposure starts raws at +0.7 EV (exposure.c)
    #expect(abs(ev.defaultValue - 0.7) < 1e-6)
    // no $DESCRIPTION: the label is the field name
    #expect(ev.label == "exposure")

    let black = try #require(exposure.fields.first { $0.name == "black" })
    #expect(black.label == "black level correction")

    let mode = try #require(exposure.fields.first { $0.name == "mode" })
    #expect(mode.kind == .choice)
    #expect(mode.options.map(\.label) == ["manual", "automatic"])
    #expect(mode.options.map(\.value) == [0, 1])

    let bias = try #require(exposure.fields.first { $0.name == "compensate_exposure_bias" })
    #expect(bias.kind == .toggle && bias.defaultValue == 1)
  }

  @Test func currentValuesComeWithTheSchema() throws {
    let s = try session()
    let start = try #require(s.get(op: "exposure", field: "exposure"))
    let ev = try #require(s.modules().first { $0.op == "exposure" }?.fields.first { $0.name == "exposure" })
    #expect(ev.value == start)
  }

  @Test func typedValuesRoundTrip() throws {
    let s = try session()
    #expect(s.set(op: "exposure", field: "mode", value: 1))
    #expect(s.get(op: "exposure", field: "mode") == 1)
    #expect(s.set(op: "exposure", field: "compensate_exposure_bias", value: 1))
    #expect(s.get(op: "exposure", field: "compensate_exposure_bias") == 1)
    // the queued value is what the schema reports until it is rendered
    _ = s.render()
    let fields = try #require(s.modules().first { $0.op == "exposure" }?.fields)
    #expect(fields.first { $0.name == "mode" }?.value == 1)
  }

  @Test func disablingAModuleChangesTheRender() throws {
    let s = try session()
    let before = try #require(s.render())
    #expect(s.isEnabled(op: "exposure") == true)
    let generation = s.generation
    #expect(s.setEnabled(op: "exposure", false))
    #expect(s.generation > generation)
    #expect(s.isEnabled(op: "exposure") == false)
    let after = try #require(s.render())
    #expect(s.modules().first { $0.op == "exposure" }?.enabled == false)
    // the raw's default exposure is positive, so the image gets darker
    #expect(meanLevel(after) < meanLevel(before) * 0.95)
  }

  @Test func unknownModulesAndFieldsAreRejected() throws {
    let s = try session()
    #expect(!s.set(op: "nonexistent", field: "x", value: 1))
    #expect(!s.set(op: "exposure", field: "nonexistent", value: 1))
    #expect(!s.setEnabled(op: "nonexistent", true))
    #expect(s.get(op: "exposure", field: "nonexistent") == nil)
    #expect(s.isEnabled(op: "nonexistent") == nil)
  }
}

@Suite(.serialized) @MainActor
struct VisibilityTests {
  let session: EditSession
  let modules: [String: ModuleInfo]

  init() throws {
    session = try #require(Fixture.engine.open(path: Fixture.raw))
    modules = Dictionary(session.modules().filter { $0.instance == 0 }.map { ($0.op, $0) },
                         uniquingKeysWith: { a, _ in a })
  }

  func shown(_ op: String, _ values: [String: Double] = [:]) throws -> [String] {
    let m = try #require(modules[op])
    var all = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    all.merge(values) { _, new in new }
    return ParamRules.visibleFields(of: m, values: all, image: session.image).map(\.name)
  }

  /// the same, for an image of other traits than the fixture
  func shown(_ op: String, image: ImageTraits, _ values: [String: Double] = [:]) throws -> [String] {
    let m = try #require(modules[op])
    var all = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    all.merge(values) { _, new in new }
    return ParamRules.visibleFields(of: m, values: all, image: image).map(\.name)
  }

  @Test func theFixtureIsABayerRaw() {
    #expect(session.image.contains(.raw))
    #expect(session.image.contains(.bayer))
    #expect(!session.image.contains(.xtrans))
    #expect(!session.image.contains(.monochrome))
  }

  @Test func undescribedChoicesAreLegacy() throws {
    let illuminant = try #require(modules["channelmixerrgb"]?.fields.first { $0.name == "illuminant" })
    #expect(illuminant.options.first { $0.value == 2 }?.legacy == false)
    // detect from surfaces: hidden in darktable's menu, kept for old edits
    #expect(illuminant.options.first { $0.value == 8 }?.legacy == true)
  }

  @Test func exposureShowsTheSettingsOfItsMode() throws {
    let manual = try shown("exposure", ["mode": 0])
    #expect(manual.contains("exposure") && !manual.contains("deflicker_percentile"))
    let automatic = try shown("exposure", ["mode": 1])
    #expect(automatic.contains("deflicker_percentile") && automatic.contains("deflicker_target_level"))
    #expect(!automatic.contains("exposure"))
    #expect(manual.contains("black") && automatic.contains("black"))
  }

  @Test func highlightsShowsTheSettingsOfItsMethod() throws {
    let opposed = try shown("highlights", ["mode": 5])
    #expect(opposed.contains("clip") && !opposed.contains("iterations") && !opposed.contains("recovery"))
    let laplacian = try shown("highlights", ["mode": 3])
    #expect(laplacian.contains("iterations") && laplacian.contains("noise_level"))
    let segments = try shown("highlights", ["mode": 4, "recovery": 0])
    #expect(segments.contains("recovery") && !segments.contains("strength"))
    #expect(try shown("highlights", ["mode": 4, "recovery": 5]).contains("strength"))
  }

  @Test func settingsDarktableNeverShowsAreHidden() throws {
    // a profile menu of C names: darktable builds its own control for it
    #expect(!(try shown("colorin")).contains("type"))
    #expect(!(try shown("colorout")).contains("intent"))
    #expect(!(try shown("channelmixerrgb")).contains("normalize_R"))
    #expect(!(try shown("temperature")).contains("preset"))
  }

  @Test func demosaicOffersTheMethodsOfTheSensor() throws {
    let m = try #require(modules["demosaic"])
    let method = try #require(m.fields.first { $0.name == "demosaicing_method" })
    let values = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    let offered = ParamRules.options(of: method, in: m, values: values, image: session.image).map(\.value)
    #expect(offered.contains(5) && offered.contains(1))  // RCD, AMaZE
    #expect(!offered.contains(1025))                      // Markesteijn: X-Trans only
    #expect(try shown("demosaic", ["demosaicing_method": 6]).contains("lmmse_refine"))
    #expect(!(try shown("demosaic", ["demosaicing_method": 5])).contains("lmmse_refine"))
  }

  @Test func colorCalibrationShowsTheIlluminantsSettings() throws {
    #expect(try shown("channelmixerrgb", ["illuminant": 4]).contains("illum_fluo"))
    #expect(!(try shown("channelmixerrgb", ["illuminant": 11])).contains("illum_fluo"))
    #expect(try shown("channelmixerrgb", ["illuminant": 2]).contains("temperature"))
    #expect(try shown("channelmixerrgb", ["illuminant": 7]).contains("x"))
    let bypass = try shown("channelmixerrgb", ["adaptation": 4, "illuminant": 2])
    #expect(!bypass.contains("illuminant") && !bypass.contains("temperature"))
  }

  @Test func sigmoidShowsPrimariesForPerChannelOnly() throws {
    #expect(try shown("sigmoid", ["color_processing": 0]).contains("red_inset"))
    let ratio = try shown("sigmoid", ["color_processing": 1])
    #expect(!ratio.contains("red_inset") && !ratio.contains("hue_preservation"))
  }

  @Test func colorBalanceShowsEverySetting() throws {
    // colorbalancergb.c gui_changed only repaints; every field has a widget
    let m = try #require(modules["colorbalancergb"])
    #expect(try shown("colorbalancergb") == m.fields.map(\.name))
  }

  @Test func toneEqualizerShowsTheFiltersSettings() throws {
    let none = try shown("toneequal", ["details": 0])
    #expect(!none.contains("blending") && !none.contains("feathering") && !none.contains("iterations"))
    #expect(!none.contains("quantization") && !none.contains("contrast_boost"))
    #expect(none.contains("exposure_boost") && none.contains("method") && none.contains("noise"))
    let averaged = try shown("toneequal", ["details": 3])
    #expect(averaged.contains("blending") && averaged.contains("quantization"))
    #expect(!averaged.contains("contrast_boost"))
    #expect(try shown("toneequal", ["details": 4]).contains("contrast_boost"))
    // a log-scaled curve smoothing slider in darktable, not this value
    #expect(!(try shown("toneequal")).contains("smoothing"))
  }

  @Test func denoiseShowsTheSettingsOfItsMode() throws {
    let nlm = try shown("denoiseprofile", ["mode": 0])
    #expect(nlm.contains("radius") && nlm.contains("nbhood") && nlm.contains("central_pixel_weight"))
    #expect(!nlm.contains("wavelet_color_mode") && !nlm.contains("overshooting"))
    #expect(nlm.contains("shadows") && nlm.contains("bias") && nlm.contains("strength"))
    let nlmAuto = try shown("denoiseprofile", ["mode": 3])
    #expect(!nlmAuto.contains("radius") && !nlmAuto.contains("scattering"))
    #expect(nlmAuto.contains("central_pixel_weight") && nlmAuto.contains("overshooting"))
    #expect(!nlmAuto.contains("shadows") && !nlmAuto.contains("bias"))
    let wavelets = try shown("denoiseprofile", ["mode": 1])
    #expect(wavelets.contains("wavelet_color_mode") && !wavelets.contains("radius"))
    #expect(!(try shown("denoiseprofile", ["mode": 1, "use_new_vst": 0])).contains("wavelet_color_mode"))
    #expect(!(try shown("denoiseprofile", ["mode": 1, "use_new_vst": 0])).contains("shadows"))
    // upgrade toggles show only while there is something to upgrade
    #expect(!wavelets.contains("use_new_vst") && !wavelets.contains("fix_anscombe_and_nlmeans_norm"))
    #expect(try shown("denoiseprofile", ["use_new_vst": 0]).contains("use_new_vst"))
  }

  @Test func denoiseHidesTheVarianceMode() throws {
    let m = try #require(modules["denoiseprofile"])
    let mode = try #require(m.fields.first { $0.name == "mode" })
    var values = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    values["mode"] = 1
    #expect(!ParamRules.options(of: mode, in: m, values: values, image: session.image).map(\.value).contains(2))
    values["mode"] = 2
    #expect(ParamRules.options(of: mode, in: m, values: values, image: session.image).map(\.value).contains(2))
  }

  @Test func lensShowsTheSettingsOfItsMethod() throws {
    let lensfun = try shown("lens", ["method": 1, "tca_override": 0])
    #expect(lensfun.contains("target_geom") && lensfun.contains("scale") && lensfun.contains("tca_override"))
    #expect(!lensfun.contains("tca_r") && !lensfun.contains("cor_dist_ft") && !lensfun.contains("scale_md"))
    #expect(try shown("lens", ["method": 1, "tca_override": 1]).contains("tca_r"))
    let metadata = try shown("lens", ["method": 0, "md_version": 1])
    #expect(metadata.contains("cor_dist_ft") && metadata.contains("scale_md") && metadata.contains("cor_ca_r_ft"))
    #expect(!metadata.contains("target_geom") && !metadata.contains("tca_override"))
    #expect(!(try shown("lens", ["method": 0, "md_version": 0])).contains("cor_ca_r_ft"))
    let vignette = try shown("lens", ["method": 2])
    #expect(!vignette.contains("modify_flags") && !vignette.contains("scale") && !vignette.contains("scale_md"))
    #expect(vignette.contains("v_strength") && vignette.contains("method"))
    for hidden in ["crop", "focal", "aperture", "distance", "scale_md_v1", "has_been_set"] {
      #expect(!lensfun.contains(hidden) && !metadata.contains(hidden))
    }
  }

  @Test func colorEqualizerShowsFilterSettingsWhenGuided() throws {
    let guided = try shown("colorequal", ["use_filter": 1])
    #expect(guided.contains("threshold") && guided.contains("param_size") && guided.contains("chroma_size"))
    let plain = try shown("colorequal", ["use_filter": 0])
    #expect(!plain.contains("threshold") && !plain.contains("contrast"))
    #expect(!plain.contains("chroma_size") && !plain.contains("param_size"))
    #expect(plain.contains("white_level") && plain.contains("hue_red"))
  }

  @Test func perspectiveShowsTheSpecificLensModel() throws {
    let generic = try shown("ashift", ["mode": 0])
    #expect(!generic.contains("f_length") && !generic.contains("crop_factor") && !generic.contains("aspect"))
    let specific = try shown("ashift", ["mode": 1])
    #expect(specific.contains("f_length") && specific.contains("crop_factor") && specific.contains("aspect"))
    for hidden in ["orthocorr", "cl", "cr", "ct", "cb", "last_drawn_lines_count"] {
      #expect(!specific.contains(hidden))
    }
    #expect(specific.contains("rotation") && specific.contains("cropmode"))
  }
  @Test func localContrastShowsMidtonesForLaplacianOnly() throws {
    // bilat.c gui_changed: sigma_r and sigma_s show in both modes, as
    // highlights/shadows or contrast/coarseness
    let laplacian = try shown("bilat", ["mode": 1])
    #expect(laplacian.contains("midtone") && laplacian.contains("sigma_r") && laplacian.contains("detail"))
    let bilateral = try shown("bilat", ["mode": 0])
    #expect(!bilateral.contains("midtone"))
    #expect(bilateral.contains("sigma_r") && bilateral.contains("sigma_s") && bilateral.contains("detail"))
  }

  @Test func blursShowsTheSettingsOfItsType() throws {
    let lens = try shown("blurs", ["type": 0])
    #expect(lens.contains("blades") && lens.contains("concavity") && lens.contains("rotation") && lens.contains("linearity"))
    #expect(!lens.contains("angle") && !lens.contains("curvature") && !lens.contains("offset"))
    let motion = try shown("blurs", ["type": 1])
    #expect(motion.contains("angle") && motion.contains("curvature") && motion.contains("offset"))
    #expect(!motion.contains("blades") && !motion.contains("linearity"))
    #expect(try shown("blurs", ["type": 2]) == ["type", "radius"])
  }

  @Test func rawOnlyModulesHideTheirSettingsForOtherImages() throws {
    #expect(try shown("cacorrect").contains("iterations"))
    #expect(try shown("cacorrect", image: [.raw, .xtrans]).isEmpty)
    #expect(try shown("cacorrect", image: [.raw, .bayer4]).isEmpty)
    #expect(try shown("cacorrect", image: []).isEmpty)
    #expect(try shown("hotpixels").contains("strength"))
    #expect(try shown("hotpixels", image: [.raw, .xtrans]).contains("strength"))
    #expect(try shown("hotpixels", image: []).isEmpty)
  }

  @Test func colorHarmonizerShowsTheAnchorOrTheCustomNodes() throws {
    let rule = try shown("colorharmonizer", ["rule": 3])
    #expect(rule.contains("anchor_hue") && !rule.contains("num_custom_nodes"))
    let custom = try shown("colorharmonizer", ["rule": 9])
    #expect(!custom.contains("anchor_hue") && custom.contains("num_custom_nodes"))
    #expect(custom.contains("pull_strength") && custom.contains("smoothing"))
  }

  @Test func unbreakProfileShowsTheSettingsOfItsMode() throws {
    let log = try shown("profile_gamma", ["mode": 0])
    #expect(log.contains("grey_point") && log.contains("dynamic_range") && log.contains("security_factor"))
    #expect(!log.contains("linear") && !log.contains("gamma"))
    let gamma = try shown("profile_gamma", ["mode": 1])
    #expect(gamma.contains("linear") && gamma.contains("gamma") && !gamma.contains("grey_point"))
  }

  @Test func compositeAndWatermarkShowScaleDetailsForAdvancedOnly() throws {
    for op in ["overlay", "watermark"] {
      let image = try shown(op, ["scale_base": 0])
      #expect(!image.contains("scale_img") && !image.contains("scale_svg"))
      #expect(image.contains("scale") && image.contains("opacity"))
      let advanced = try shown(op, ["scale_base": 4])
      #expect(advanced.contains("scale_img") && advanced.contains("scale_svg"))
    }
    // the overlaid image is picked by drag and drop, not by its id
    #expect(!(try shown("overlay")).contains("imgid"))
  }

  @Test func retouchShowsTheSettingsOfItsAlgorithm() throws {
    let heal = try shown("retouch", ["algorithm": 2])
    #expect(heal.contains("algorithm"))
    #expect(!heal.contains("blur_type") && !heal.contains("fill_mode") && !heal.contains("fill_brightness"))
    let blur = try shown("retouch", ["algorithm": 3])
    #expect(blur.contains("blur_type") && blur.contains("blur_radius") && !blur.contains("fill_mode"))
    let fill = try shown("retouch", ["algorithm": 4])
    #expect(fill.contains("fill_mode") && fill.contains("fill_brightness") && !fill.contains("blur_radius"))
    // the wavelet bar is a control of its own; max_heal_iter has none
    for hidden in ["num_scales", "curr_scale", "merge_from_scale", "max_heal_iter"] {
      #expect(!fill.contains(hidden))
    }
    let m = try #require(modules["retouch"])
    let algorithm = try #require(m.fields.first { $0.name == "algorithm" })
    var values = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    values["algorithm"] = 2
    #expect(!ParamRules.options(of: algorithm, in: m, values: values, image: session.image).map(\.value).contains(0))
  }

  @Test func settingsWithoutAWidgetAreHidden() throws {
    #expect(!(try shown("dither")).contains("palette"))
    #expect(!(try shown("lut3d")).contains("nb_keypoints"))
    let film = try shown("spektrafilm")
    // the film, paper and format menus set these
    for hidden in ["film_hash", "lut_hash", "paper_hash", "upsampling_hash", "pack_hash", "scan_film",
                   "development_min", "print_development_min", "film_format_mm"] {
      #expect(!film.contains(hidden))
    }
    #expect(film.contains("exposure_ev"))
  }

  @Test func colorReconstructionShowsTheHueForHuePrecedence() throws {
    #expect(try shown("colorreconstruct", ["precedence": 2]).contains("hue"))
    let none = try shown("colorreconstruct", ["precedence": 0])
    #expect(!none.contains("hue") && none.contains("threshold"))
    #expect(try shown("colorreconstruct", image: [.raw, .monochrome]).isEmpty)
  }

  @Test func levelsShowsPercentilesInAutomaticModeOnly() throws {
    #expect(try shown("levels", ["mode": 0]) == ["mode"])
    let automatic = try shown("levels", ["mode": 1])
    #expect(automatic.contains("black") && automatic.contains("gray") && automatic.contains("white"))
  }

  @Test func curvesAndLevelsShowColorPreservationForLinkedChannels() throws {
    #expect(try shown("rgbcurve", ["curve_autoscale": 0]).contains("preserve_colors"))
    #expect(!(try shown("rgbcurve", ["curve_autoscale": 1])).contains("preserve_colors"))
    #expect(try shown("rgblevels", ["autoscale": 0]).contains("preserve_colors"))
    #expect(!(try shown("rgblevels", ["autoscale": 1])).contains("preserve_colors"))
    #expect(try shown("tonecurve", ["tonecurve_autoscale_ab": 3]).contains("preserve_colors"))
    let lab = try shown("tonecurve", ["tonecurve_autoscale_ab": 1])
    #expect(!lab.contains("preserve_colors"))
    #expect(!lab.contains("tonecurve_preset") && !lab.contains("tonecurve_unbound_ab"))
    // the modes and middle gray belong to the curve editor, which sets
    // what goes with them
    #expect(!lab.contains("tonecurve_autoscale_ab"))
    let rgb = try shown("rgbcurve", ["curve_autoscale": 0])
    #expect(!rgb.contains("curve_autoscale") && !rgb.contains("compensate_middle_grey"))
  }

  @Test func baseCurveShowsFusionSettingsWhenFusing() throws {
    let single = try shown("basecurve", ["exposure_fusion": 0])
    #expect(!single.contains("exposure_stops") && !single.contains("exposure_bias"))
    let fused = try shown("basecurve", ["exposure_fusion": 2])
    #expect(fused.contains("exposure_stops") && fused.contains("exposure_bias"))
  }

  @Test func legacyColorBalanceHidesTheMasterSettings() throws {
    let sop = try shown("colorbalance", ["mode": 1])
    #expect(sop.contains("saturation") && sop.contains("contrast") && sop.contains("grey"))
    #expect(try shown("colorbalance", ["mode": 2]) == ["mode"])
  }

  /// the settings left out, given these values: hidden by darktable's
  /// rules or grayed out there, which the inspector hides as well
  func hidden(_ op: String, image: ImageTraits? = nil, _ values: [String: Double] = [:]) throws -> Set<String> {
    let m = try #require(modules[op])
    var all = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    all.merge(values) { _, new in new }
    let shown = ParamRules.visibleFields(of: m, values: all, image: image ?? session.image).map(\.name)
    return Set(m.fields.map(\.name)).subtracting(shown)
  }

  /// what a change hides, among the settings shown before it
  func hides(_ op: String, _ base: [String: Double], _ change: [String: Double]) throws -> Set<String> {
    try hidden(op, base.merging(change) { _, new in new }).subtracting(hidden(op, base))
  }

  @Test func demosaicHidesCaptureSharpeningWhileItIsOff() throws {
    let on: [String: Double] = ["demosaicing_method": 0, "cs_enabled": 1, "cs_boost": 1]
    #expect(try hides("demosaic", on, ["cs_enabled": 0]) == ["cs_radius", "cs_thrs", "cs_boost", "cs_iter", "cs_center"])
    #expect(try hides("demosaic", on, ["cs_boost": 0]) == ["cs_center"])
    // the switch stays, to turn it back on
    #expect(!(try hidden("demosaic", ["demosaicing_method": 0, "cs_enabled": 0])).contains("cs_enabled"))
  }

  @Test func colorCalibrationHidesAdaptationForCameraIlluminants() throws {
    for illuminant in [10.0, 11] {
      #expect(try hidden("channelmixerrgb", ["illuminant": illuminant]).contains("adaptation"))
    }
    #expect(!(try hidden("channelmixerrgb", ["illuminant": 1])).contains("adaptation"))
  }

  @Test func filmicHidesReconstructionWhileItIsOff() throws {
    let on: [String: Double] = ["enable_highlight_reconstruction": 1, "reconstruct_bloom_vs_details": 100]
    #expect(try hides("filmicrgb", on, ["enable_highlight_reconstruction": 0])
            == ["reconstruct_bloom_vs_details", "reconstruct_grey_vs_color", "reconstruct_structure_vs_texture"])
    // full bloom: structure against texture makes no difference
    #expect(try hides("filmicrgb", on, ["reconstruct_bloom_vs_details": -100]) == ["reconstruct_structure_vs_texture"])
  }

  @Test func vignetteHidesTheRatioWhenItIsAutomatic() throws {
    #expect(try hides("vignette", ["autoratio": 0], ["autoratio": 1]) == ["whratio"])
  }

  @Test func saturationCurveHidesTheGuidedFilter() throws {
    let filter: Set = ["gf_radius", "gf_feathering", "gf_protect_from", "gf_protect_to", "noise_protection"]
    let on: [String: Double] = ["formula": 1, "use_guided_filter": 1]
    #expect(try hides("satcurvergb", on, ["formula": 0]) == filter.union(["use_guided_filter"]))
    #expect(try hides("satcurvergb", on, ["use_guided_filter": 0]) == filter)
  }

  @Test func framingHidesTheFrameLineWithoutABorder() throws {
    let line: Set = ["frame_size", "frame_offset"]
    let framed: [String: Double] = ["size": 0.1, "pos_h": 0.5, "pos_v": 0.5]
    #expect(try hides("borders", framed, ["size": 0]) == line)
    #expect(try hides("borders", framed, ["pos_h": 0]) == line)
    #expect(try hides("borders", framed, ["pos_v": 1]) == line)
  }

  @Test func spektrafilmHidesEffectsThatAreOff() throws {
    let all: [String: Double] = ["halation_on": 1, "grain_on": 1, "diffusion_on": 1, "print_diffusion_on": 1,
                                 "boost_ev": 1, "scan_film": 0, "scan_black_correction": 1, "scan_white_correction": 1]
    func off(_ change: [String: Double]) throws -> Set<String> { try hides("spektrafilm", all, change) }
    #expect(try off(["halation_on": 0]) == ["scatter_amount", "scatter_scale", "halation_amount", "halation_scale"])
    #expect(try off(["boost_ev": 0]) == ["boost_range", "protect_ev"])
    #expect(try off(["grain_on": 0]).contains("grain_usm_amount"))
    #expect(try off(["grain_on": 0]).count == 9)
    #expect(try off(["diffusion_on": 0]) == ["diffusion_filter_family", "diffusion_strength", "diffusion_scale", "diffusion_warmth"])
    #expect(try off(["print_diffusion_on": 0]) == ["print_diffusion_filter_family", "print_diffusion_strength",
                                                  "print_diffusion_scale", "print_diffusion_warmth"])
    #expect(try off(["scan_black_correction": 0]) == ["scan_black_level"])
    #expect(try off(["scan_white_correction": 0]) == ["scan_white_level"])
    // scanning the film skips the print stage
    let scan = try off(["scan_film": 1])
    for print in ["print_exposure_ev", "print_auto_exposure", "print_contrast", "print_gamma_r", "print_gamma_g",
                  "print_gamma_b", "filter_m", "filter_y", "print_diffusion_on", "print_diffusion_strength",
                  "preflash_exposure", "preflash_m_shift", "preflash_y_shift", "glare_percent"] {
      #expect(scan.contains(print), "\(print)")
    }
    #expect(!scan.contains("exposure_ev"))
  }

  @Test func theFixturesTraitsComeFromItsMetadata() {
    // a 16-bit Bayer raw with no DNG opcodes
    #expect(session.image.contains(.integerRaw))
    #expect(session.image.isDisjoint(with: [.dngGainMap, .dngLensCorrection, .dngWarp, .dngVignette]))
  }

  @Test func highlightPreservationSettingsNeedACameraThatUsedIt() throws {
    let raw: ImageTraits = [.raw, .bayer, .integerRaw]
    #expect(!(try shown("exposure", image: raw, ["mode": 0])).contains("compensate_hilite_pres"))
    #expect(try shown("exposure", image: raw.union(.highlightPreservation), ["mode": 0]).contains("compensate_hilite_pres"))
    // denoise compensates whole EV steps only
    #expect(!(try shown("denoiseprofile", image: raw.union(.highlightPreservation))).contains("compensate_hilite_pres"))
    #expect(try shown("denoiseprofile", image: raw.union([.highlightPreservation, .wholeEVHighlightPreservation]))
            .contains("compensate_hilite_pres"))
  }

  @Test func exposureHidesAutomaticModeForImagesItCannotMeasure() throws {
    #expect(try shown("exposure", image: [.raw, .bayer, .integerRaw], ["mode": 0]).contains("mode"))
    #expect(!(try shown("exposure", image: [.raw, .bayer], ["mode": 0])).contains("mode"))
    #expect(!(try shown("exposure", image: [], ["mode": 0])).contains("mode"))
    // an edit in automatic mode keeps the way back
    #expect(try shown("exposure", image: [], ["mode": 1]).contains("mode"))
  }

  @Test func rawPrepareOffersFlatFieldWithUsableGainMaps() throws {
    #expect(!(try shown("rawprepare", image: [.raw, .bayer])).contains("flat_field"))
    #expect(try shown("rawprepare", image: [.raw, .bayer, .dngGainMap]).contains("flat_field"))
  }

  @Test func lensFineTuningFollowsTheDNGsCorrections() throws {
    let md: [String: Double] = ["method": 0, "md_version": 1]
    // other makers' metadata: everything
    let maker = try shown("lens", image: [.raw, .bayer], md)
    #expect(maker.contains("cor_dist_ft") && maker.contains("cor_vig_ft") && maker.contains("cor_ca_r_ft"))
    // a DNG: no chromatic aberration fine-tuning, and only what it corrects
    let warp = try shown("lens", image: [.raw, .bayer, .dngLensCorrection, .dngWarp], md)
    #expect(warp.contains("cor_dist_ft") && !warp.contains("cor_vig_ft"))
    #expect(!warp.contains("cor_ca_r_ft") && !warp.contains("cor_ca_b_ft"))
    let vignette = try shown("lens", image: [.raw, .bayer, .dngLensCorrection, .dngVignette], md)
    #expect(!vignette.contains("cor_dist_ft") && vignette.contains("cor_vig_ft"))
  }

  @Test func lut3dOffersAColorspaceBetweenTheColorProfiles() throws {
    let all = session.modules()
    let lut3d = try #require(all.first { $0.op == "lut3d" })
    let values = Dictionary(uniqueKeysWithValues: lut3d.fields.map { ($0.name, $0.value) })
    func shown(_ pipe: PipeOrder) -> [String] {
      ParamRules.visibleFields(of: lut3d, values: values, image: session.image, pipe: pipe).map(\.name)
    }
    // where darktable puts it
    #expect(shown(PipeOrder(all)).contains("colorspace"))
    // moved after the output profile, or before the input one: the LUT
    // works in the pipe's color space as it is there
    #expect(!shown(PipeOrder(all.filter { $0.op != "lut3d" } + [lut3d])).contains("colorspace"))
    #expect(!shown(PipeOrder([lut3d] + all.filter { $0.op != "lut3d" })).contains("colorspace"))
    // the pipe unknown: shown
    #expect(try self.shown("lut3d").contains("colorspace"))
  }

  // the multipliers and the mode have controls of their own
  // (WhiteBalanceControls), which hide what color calibration takes over
  @Test func whiteBalanceHidesTheCoefficientsWhileColorCalibrationAdapts() throws {
    let wb = try #require(modules["temperature"])
    let values = Dictionary(uniqueKeysWithValues: wb.fields.map { ($0.name, $0.value) })
    #expect(ParamRules.consulted(by: "temperature") == ["channelmixerrgb"])
    let shown = ParamRules.visibleFields(of: wb, values: values, image: [.raw, .bayer]).map(\.name)
    #expect(shown == ["late_correction"])
    func adapts(_ calibration: [ParamRules.OtherModule], image: ImageTraits = [.raw, .bayer]) -> Bool {
      ParamRules.colorCalibrationAdapts(image: image, others: ["channelmixerrgb": calibration])
    }
    // darktable's default: CAT16 from the camera's illuminant
    let adapting = ParamRules.OtherModule(enabled: true, values: ["illuminant": 10, "adaptation": 1])
    #expect(adapts([adapting]))
    #expect(ParamRules.note(of: wb, image: [.raw, .bayer], others: ["channelmixerrgb": [adapting]]) != nil)
    // adaptation taken from this module, bypassed, off, or none at all
    for calibration in [
      ParamRules.OtherModule(enabled: true, values: ["illuminant": 11, "adaptation": 1]),
      ParamRules.OtherModule(enabled: true, values: ["illuminant": 2, "adaptation": 4]),
      ParamRules.OtherModule(enabled: true, values: ["illuminant": 0, "adaptation": 1]),
      ParamRules.OtherModule(enabled: false, values: ["illuminant": 10, "adaptation": 1]),
    ] {
      #expect(!adapts([calibration]))
    }
    #expect(!adapts([]))
    #expect(ParamRules.note(of: wb, image: [.raw, .bayer], others: [:]) == nil)
    // the camera's illuminant forces CAT16 even with adaptation bypassed
    #expect(adapts([ParamRules.OtherModule(enabled: true, values: ["illuminant": 10, "adaptation": 4])]))
    // monochromes are never adapted
    #expect(!adapts([adapting], image: [.raw, .monochrome]))
  }

  // develop.c dt_dev_cat_is_active(): adapting at all, from white balance's
  // illuminant too, which decides the color calibration checkbox on
  // leaving camera reference
  @Test func colorCalibrationIsActiveFromAnyIlluminant() {
    func active(_ values: [String: Double], enabled: Bool = true, image: ImageTraits = [.raw, .bayer]) -> Bool {
      ParamRules.colorCalibrationIsActive(
        image: image, others: ["channelmixerrgb": [.init(enabled: enabled, values: values)]])
    }
    #expect(active(["illuminant": 11, "adaptation": 1]))
    #expect(active(["illuminant": 10, "adaptation": 1]))
    #expect(!active(["illuminant": 0, "adaptation": 1]))
    #expect(!active(["illuminant": 2, "adaptation": 4]))
    #expect(active(["illuminant": 11, "adaptation": 4]))
    #expect(!active(["illuminant": 10, "adaptation": 1], enabled: false))
    #expect(!active(["illuminant": 10, "adaptation": 1], image: [.raw, .monochrome]))
    #expect(!ParamRules.colorCalibrationIsActive(image: [.raw], others: [:]))
  }
}
