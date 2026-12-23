import Foundation

/// the Adjust panel at the top of the inspector: everyday edits under
/// names of their own, each one a view over a module setting the module
/// list also shows (.agents/design-adjust.md, sections 2 and 3). this is
/// the table of which setting each control is, in what units, and when a
/// control is shown; writes still go through the module's own field
public enum Adjust {
  public enum Group: String, CaseIterable, Sendable {
    // Light first, as Lightroom's Basic panel leads with its tones (F85)
    case light, whiteBalance, color, film

    public var title: String {
      switch self {
      case .whiteBalance: "White Balance"
      case .light: "Light"
      case .color: "Color"
      case .film: "Film"
      }
    }
  }

  public enum Control: String, CaseIterable, Sendable {
    case exposure, blackLevel, contrast, highlights, shadows, whites, blacks
    case whiteBalancePreset, temperature, tint
    case vibrance, saturation
    /// spektrafilm's switch, in the Film header
    case film
    case filmStock, paper, filmFormat, filmDevelopment, paperDevelopment, filmExposure
    /// Lightroom's Grain Amount: spektrafilm's strength and its switch (Adjust.grain)
    case grain

    public var group: Group {
      switch self {
      case .whiteBalancePreset, .temperature, .tint: .whiteBalance
      case .exposure, .blackLevel, .contrast, .highlights, .shadows, .whites, .blacks: .light
      case .vibrance, .saturation: .color
      case .film, .filmStock, .paper, .filmFormat, .filmDevelopment, .paperDevelopment, .filmExposure, .grain: .film
      }
    }

    public var label: String {
      switch self {
      case .whiteBalancePreset: "Preset"
      case .temperature: "Temperature"
      case .tint: "Tint"
      case .exposure: "Exposure"
      // darktable's "black level correction"; not Lightroom's Blacks,
      // which is the tone mapper's end
      case .blackLevel: "Black level"
      case .contrast: "Contrast"
      case .highlights: "Highlights"
      case .shadows: "Shadows"
      case .whites: "Whites"
      case .blacks: "Blacks"
      case .vibrance: "Vibrance"
      case .saturation: "Saturation"
      case .film: "Film"
      // in Film's sub-group, and found as "Adjust › Film › Stock"
      case .filmStock: "Stock"
      case .paper: "Paper"
      case .filmFormat: "Format"
      case .filmDevelopment: "Film development"
      case .paperDevelopment: "Paper development"
      case .filmExposure: "Film exposure"
      case .grain: "Grain"
      }
    }

    /// the undo step an edit registers (design-adjust.md 2)
    public var undoName: String {
      switch self {
      case .whiteBalancePreset: "White Balance"
      case .filmStock: "Film"
      case .filmDevelopment, .paperDevelopment: "Development"
      case .filmExposure: "Film Exposure"
      case .blackLevel: "Black Level"
      default: label
      }
    }
  }

  /// the controls of a sub-group, in the order they are shown
  public static func controls(in group: Group) -> [Control] {
    Control.allCases.filter { $0.group == group }
  }

  /// what renders the image for display last, and so owns Whites and Blacks
  public enum ToneMapper: String, CaseIterable, Sendable {
    case sigmoid, filmicrgb, agx
    /// spektrafilm, rendering film and its print to the display
    case film = "spektrafilm"

    public var op: String { rawValue }
  }

  /// what Highlights and Shadows move. contrastntexture is local and
  /// edge-aware, brilliance global and cheaper (design-adjust.md,
  /// decision 1: contrastntexture if it adds under about 10 ms a pass).
  /// A3 measured on the ARW at 900x600 pt, exposure dragged: a draft pass
  /// 9.9 ms without it, 19.2 ms with it (+9.3; brilliance +1.5), and the
  /// full-resolution frame after the drag 209 ms, 282 ms with it
  public enum HighlightsShadows: CaseIterable, Sendable {
    case contrastntexture, brilliance
  }

  public static let highlightsShadows: HighlightsShadows = .contrastntexture

  /// a stored number as shown: shown = (stored - base) * scale, where base
  /// is the parameter's default for a control shown as an offset from it,
  /// else 0. a negative scale makes "+" brighten where the parameter runs
  /// the other way
  public struct Transform: Sendable, Equatable {
    public let scale: Double
    public let fromDefault: Bool

    public init(scale: Double = 1, fromDefault: Bool = false) {
      self.scale = scale
      self.fromDefault = fromDefault
    }

    public func shown(_ stored: Double, default value: Double) -> Double {
      (stored - (fromDefault ? value : 0)) * scale
    }

    public func stored(_ shown: Double, default value: Double) -> Double {
      shown / scale + (fromDefault ? value : 0)
    }

    /// a range of stored values as shown, lowest first
    func shown(_ range: ClosedRange<Double>, default value: Double) -> ClosedRange<Double> {
      let a = shown(range.lowerBound, default: value), b = shown(range.upperBound, default: value)
      return min(a, b)...max(a, b)
    }
  }

  public enum WhiteBalanceAxis: Sendable, Equatable {
    case temperature, tint
  }

  /// how a control reads and writes its module
  public enum Binding: Sendable, Equatable {
    /// a slider over one parameter, in `unit` after the transform
    case number(String, Transform, unit: String)
    case toggle(String)
    /// a menu with a control of its own (white balance presets, stocks,
    /// formats, development times)
    case menu(String)
    /// temperature or tint, both set through the red, green and blue
    /// multipliers (WhiteBalance, a port of temperature.c _temp2mul)
    case whiteBalance(WhiteBalanceAxis)
    /// the module's on switch
    case enabled
    /// an end of the curve after film (FilmLevels), a position -1...1
    case filmLevel
  }

  public struct Backing: Sendable, Equatable {
    public let op: String
    public let binding: Binding

    public init(op: String, binding: Binding) {
      self.op = op
      self.binding = binding
    }

    /// the parameter a setting's row of the generic kind shows: a
    /// slider's or a switch's, not a menu's (each menu is a control of its
    /// own)
    public var rowField: String? {
      switch binding {
      case .number(let f, _, _), .toggle(let f): f
      default: nil
      }
    }

    /// the parameter a single-field binding sets
    public var field: String? {
      switch binding {
      case .number(let f, _, _), .toggle(let f), .menu(let f): f
      case .whiteBalance, .enabled, .filmLevel: nil
      }
    }
  }

  private static let percent = Transform(scale: 100)

  /// the setting behind a control. Whites and Blacks belong to the tone
  /// mapper, under film to a curve of their own after it (FilmLevels), and
  /// have none without a tone mapper
  public static func backing(of control: Control, toneMapper: ToneMapper?,
                             highlightsShadows: HighlightsShadows = highlightsShadows) -> Backing? {
    func number(_ op: String, _ field: String, _ t: Transform, _ unit: String) -> Backing {
      Backing(op: op, binding: .number(field, t, unit: unit))
    }
    let film = ToneMapper.film.op
    switch control {
    // temperature.c:68-72
    case .whiteBalancePreset: return Backing(op: "temperature", binding: .menu("preset"))
    case .temperature: return Backing(op: "temperature", binding: .whiteBalance(.temperature))
    case .tint: return Backing(op: "temperature", binding: .whiteBalance(.tint))
    // exposure.c:70; shown in EV as exposure.c:1257 does
    case .exposure: return number("exposure", "exposure", Transform(), " EV")
    // exposure.c:69, shown as stored (:1304-1305)
    case .blackLevel: return number("exposure", "black", Transform(), "")
    // colorbalancergb.c:100, a fraction shown as a percentage (:1838)
    case .contrast: return number("colorbalancergb", "contrast", percent, "%")
    case .highlights, .shadows:
      let shadows = control == .shadows
      switch highlightsShadows {
      // contrastntexture.c:110-111, shown as stored (:1192-1198)
      case .contrastntexture:
        return number("contrastntexture", shadows ? "gain_shadows" : "gain_highlights", Transform(), "")
      // colorbalancergb.c:90, :92, percentages (:1899, :1909)
      case .brilliance:
        return number("colorbalancergb", shadows ? "brilliance_shadows" : "brilliance_highlights", percent, "%")
      }
    case .whites, .blacks:
      let whites = control == .whites
      // offsets from the default, "+" brightening
      switch toneMapper {
      // sigmoid.c:61-62: display targets in percent (sigmoid.c:412-414). a
      // higher target lifts that end
      case .sigmoid:
        return number("sigmoid", whites ? "display_white_target" : "display_black_target",
                      Transform(fromDefault: true), "%")
      // filmicrgb.c:170-171 and agx.c:107-108: the scene exposures that map
      // to the ends of the log range. lowering either maps a scene value
      // higher in it (filmicrgb.c:3937-3938, agx.c:852-853), so "+" lowers
      case .filmicrgb:
        return number("filmicrgb", whites ? "white_point_source" : "black_point_source",
                      Transform(scale: -1, fromDefault: true), " EV")
      case .agx:
        return number("agx", whites ? "range_white_relative_ev" : "range_black_relative_ev",
                      Transform(scale: -1, fromDefault: true), " EV")
      case .film: return Backing(op: FilmLevels.op, binding: .filmLevel)
      case nil: return nil
      }
    // colorbalancergb.c:98 (:1832) and :82 (:1871)
    case .vibrance: return number("colorbalancergb", "vibrance", percent, "%")
    case .saturation: return number("colorbalancergb", "saturation_global", percent, "%")
    case .film: return Backing(op: film, binding: .enabled)
    // spektrafilm.c:193, :201, :296, :325-326
    case .filmStock: return Backing(op: film, binding: .menu("film_hash"))
    case .paper: return Backing(op: film, binding: .menu("paper_hash"))
    case .filmFormat: return Backing(op: film, binding: .menu("film_format_mm"))
    case .filmDevelopment: return Backing(op: film, binding: .menu("development_min"))
    case .paperDevelopment: return Backing(op: film, binding: .menu("print_development_min"))
    // spektrafilm.c:202, :247-248
    case .filmExposure: return number(film, "exposure_ev", Transform(), " EV")
    // the strength; Adjust.grain sets grain_on along with it
    case .grain: return number(film, "grain_amount", Transform(), "")
    }
  }

  /// spektrafilm renders film only with its data, as the app's switch
  /// decides it (DarkroomApp, ViewTransforms.switching's filmUsable)
  static func filmRenders(_ film: SpektrafilmPack?) -> Bool { film?.usable == true }

  /// the tone mapper: spektrafilm while it is on and renders, else the
  /// last of sigmoid, filmic and AgX that is on, in pipe order; darktable
  /// allows more than one (design-adjust.md 3). nil for none
  public static func toneMapper(in modules: [ModuleInfo], film: SpektrafilmPack? = nil) -> ToneMapper? {
    toneMapperModule(in: modules, film: film).map { ToneMapper(rawValue: $0.op)! }
  }

  private static func toneMapperModule(in modules: [ModuleInfo], film: SpektrafilmPack?) -> ModuleInfo? {
    let on = modules.filter { $0.enabled && !$0.deprecated }
    if filmRenders(film), let spektrafilm = on.last(where: { $0.op == ToneMapper.film.op }) { return spektrafilm }
    let mappers = Set([ToneMapper.sigmoid, .filmicrgb, .agx].map(\.op))
    return on.last { mappers.contains($0.op) }
  }

  /// the instance a module's controls act on: the last in pipe order, as
  /// darktable's shortcuts pick by default (imageop.c:4425-4462,
  /// accel/select_order in darktableconfig.xml.in). a deprecated one is
  /// not offered. `modules` are in pipe order, as the engine lists them
  static func instance(of op: String, in modules: [ModuleInfo]) -> ModuleInfo? {
    modules.last { $0.op == op && !$0.deprecated && !$0.hidden }
  }

  /// the module instance a control reads and writes; for Whites and
  /// Blacks, the tone mapper that is on, or under film the curve after it,
  /// which is made when one of them first leaves 0
  public static func module(for control: Control, in modules: [ModuleInfo], film: SpektrafilmPack? = nil,
                            highlightsShadows: HighlightsShadows = highlightsShadows) -> ModuleInfo? {
    if control == .whites || control == .blacks {
      guard let mapper = toneMapperModule(in: modules, film: film) else { return nil }
      return mapper.op == ToneMapper.film.op ? FilmLevels.instance(in: modules) : mapper
    }
    guard let backing = backing(of: control, toneMapper: nil, highlightsShadows: highlightsShadows) else { return nil }
    return instance(of: backing.op, in: modules)
  }

  /// a slider's span and typed limits in shown units: the module
  /// setting's (SliderRange, darktable's soft range) through the transform
  public static func sliderRange(of control: Control, module: ModuleInfo, toneMapper: ToneMapper?,
                                 highlightsShadows: HighlightsShadows = highlightsShadows) -> SliderRange? {
    guard let backing = backing(of: control, toneMapper: toneMapper, highlightsShadows: highlightsShadows),
          case .number(let name, let t, _) = backing.binding, backing.op == module.op,
          let field = module.fields.first(where: { $0.name == name }),
          let row = SliderRange.of(field, op: module.op, display: nil) else { return nil }
    let range = span(of: control, row: row)
    return SliderRange(everyday: t.shown(range.everyday, default: field.defaultValue),
                       limits: t.shown(range.limits, default: field.defaultValue))
  }

  /// a control's slider from its module row's, in the parameter's units:
  /// the same, but Vibrance spans its whole -100..+100%, as Lightroom's and
  /// Saturation do, where darktable's soft range stops at ±50%
  /// (colorbalancergb.c:1832)
  public static func span(of control: Control, row: SliderRange) -> SliderRange {
    control == .vibrance ? SliderRange(everyday: row.limits, limits: row.limits) : row
  }

  /// darktable's names for the modules Adjust uses (each module's name())
  private static let moduleNames = [
    "temperature": "white balance", "exposure": "exposure", "colorbalancergb": "color balance rgb",
    "contrastntexture": "contrast & texture", "spektrafilm": "spektrafilm", "tonecurve": "tone curve",
  ]

  /// the stock rules for film's menus, which the module's own pickers
  /// follow too (StockPickers, SpektrafilmControls.swift): a slide has no
  /// print stage (spektrafilm.c _update_print_sensitivity()), and a
  /// development menu needs more than one time to choose from
  /// (_development_widget_update()). `values` are spektrafilm's
  public static func filmVisibility(of control: Control, values: [String: Double],
                                    film: SpektrafilmPack) -> ParamRules.Visibility {
    switch control {
    case .paper: return ParamRules.when(film.film(values)?.positive != true, "Slide film isn't printed.")
    case .filmDevelopment:
      return ParamRules.when(film.film(values)?.offersDevelopment == true,
                             "This film is characterized at one development time.")
    case .paperDevelopment:
      if film.paperChoice(values) == .scan { return .hidden(because: "Doesn't apply while the film is scanned.") }
      return ParamRules.when(film.paper(values)?.offersDevelopment == true,
                             "This paper is characterized at one development time.")
    default: return .shown
    }
  }

  /// whether a control is shown, and why not. a control whose module is
  /// off stays (touching it turns the module on); one whose module is
  /// missing, not built or deprecated, is hidden. Whites and Blacks
  /// follow the tone mapper (decision 2): Blacks only under sigmoid, both
  /// under filmic, AgX and film. Film's settings show while
  /// spektrafilm is on and has its data. the backing module's own rules
  /// (ParamRules) still apply
  public static func visibility(of control: Control, in modules: [ModuleInfo], image: ImageTraits,
                                film: SpektrafilmPack?,
                                highlightsShadows: HighlightsShadows = highlightsShadows) -> ParamRules.Visibility {
    if control == .whites || control == .blacks {
      switch toneMapper(in: modules, film: film) {
      case nil: return .hidden(because: "Needs a tone mapper: sigmoid, filmic rgb or AgX.")
      case .film:
        // shown before its curve is made
        return ParamRules.when(instance(of: FilmLevels.op, in: modules) != nil, "Needs the tone curve module.")
      // a white target below 100% dims the whole image rather than
      // setting a clipping point (design-adjust.md 2b)
      case .sigmoid where control == .whites: return .hidden(because: "Sigmoid's white target only dims the image.")
      default: break
      }
    }
    let mapper = toneMapper(in: modules, film: film)
    guard let bound = backing(of: control, toneMapper: mapper, highlightsShadows: highlightsShadows),
          let instance = module(for: control, in: modules, film: film, highlightsShadows: highlightsShadows)
    else {
      let op = backing(of: control, toneMapper: nil, highlightsShadows: highlightsShadows)?.op ?? ""
      return .hidden(because: "Needs the \(moduleNames[op] ?? op) module.")
    }
    let values = Dictionary(instance.fields.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a })
    let others = Dictionary(uniqueKeysWithValues: ParamRules.consulted(by: instance.op).map { op in
      (op, modules.filter { $0.op == op }.map {
        ParamRules.OtherModule(enabled: $0.enabled,
                               values: Dictionary($0.fields.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a }))
      })
    })

    if control.group == .film, control != .film {
      guard instance.enabled else { return .hidden(because: "Applies with film emulation on.") }
      guard let film, filmRenders(film) else { return .hidden(because: "Needs the film data.") }
      let stocks = filmVisibility(of: control, values: values, film: film)
      if stocks != .shown { return stocks }
    }

    if bound.binding == .whiteBalance(.temperature) || bound.binding == .whiteBalance(.tint),
       ParamRules.colorCalibrationAdapts(image: image, others: others) {
      return .hidden(because: ParamRules.colorCalibrationSetsWhiteBalance)
    }

    // the module's own rule for a setting Adjust shows with a generic
    // control. one darktable shows with a control of its own (.never)
    // is shown here too
    switch bound.binding {
    case .number(var name, _, _), .toggle(var name):
      // Grain is the switch too: spektrafilm's strength shows with grain on
      // only, the switch always
      if control == .grain { name = "grain_on" }
      let context = ParamRules.Context(values: values, image: image, pipe: PipeOrder(modules), module: instance.id,
                                       others: others, film: film)
      let v = ParamRules.rules[instance.op]?.visible(name, context) ?? .shown
      return v == .never ? .shown : v
    default:
      return .shown
    }
  }
}

// MARK: the panel

extension Adjust {
  /// the controls the panel has (design-adjust.md 5, A2-A6). film's
  /// format is offered with every stock: the pack's profiles name no
  /// formats of their own, and darktable lists every still and cine
  /// format for each (spektrafilm.c:549-562), so there is always more
  /// than one to choose (design-adjust.md 2d)
  public static let inPanel: [Control] = [.exposure, .blackLevel, .contrast, .highlights, .shadows, .whites, .blacks,
                                          .whiteBalancePreset, .temperature, .tint, .vibrance, .saturation,
                                          .film, .filmStock, .paper, .filmDevelopment, .paperDevelopment,
                                          .filmFormat, .filmExposure, .grain]

  /// how a control's slider shows its parameter: as the module's row
  /// does, or for a control shown as an offset from the default (Whites
  /// and Blacks), in the row's units and decimals but through the
  /// control's transform, 0 at the image's default
  public static func display(of control: Control, field: ParamField, op: String, values: [String: Double],
                             toneMapper: ToneMapper?) -> FieldDisplay? {
    let row = ParamRules.display(of: field, op: op, values: values)
    guard case .number(_, let t, let unit) = backing(of: control, toneMapper: toneMapper)?.binding,
          t.fromDefault else { return row }
    let scale = (row?.scale ?? 1) * t.scale
    let base = row?.defaultValue ?? field.defaultValue
    let range = row?.range ?? field.min.flatMap { lo in field.max.map { lo...$0 } } ?? base...base
    return FieldDisplay(label: control.label, range: range, defaultValue: row?.defaultValue, scale: scale,
                        offset: -base * scale, unit: unit, fractionLength: row?.fractionLength ?? 2,
                        help: row?.help)
  }

  /// the stored value a control's slider is centered on, nil for a slider
  /// that runs straight. under sigmoid, Blacks' everyday span is 0..1%
  /// with the default 0.0152% at its far left; Lightroom's Blacks sit in
  /// the middle, so its slider is centered on the image's default, as
  /// Adjust.display shows 0 there
  public static func sliderCenter(of control: Control, field: ParamField, op: String, values: [String: Double],
                                  toneMapper: ToneMapper?) -> Double? {
    guard control == .blacks, toneMapper == .sigmoid, op == ToneMapper.sigmoid.op else { return nil }
    return ParamRules.display(of: field, op: op, values: values)?.defaultValue ?? field.defaultValue
  }

  /// Grain as Lightroom's Amount shows it: spektrafilm's strength while
  /// grain is on, else 0. `values` are spektrafilm's
  public static func grainAmount(_ values: [String: Double]) -> Double {
    (values["grain_on"] ?? 0) != 0 ? values["grain_amount"] ?? 0 : 0
  }

  /// what Grain set to `amount` sets: 0 turns grain off, keeping the
  /// strength the module's switch brings back; more turns it on at that
  /// strength (spektrafilm.c:247-248; it renders grain only with both,
  /// :2579)
  public static func grain(_ amount: Double) -> [String: Double] {
    amount > 0 ? ["grain_on": 1, "grain_amount": amount] : ["grain_on": 0]
  }

  /// a sub-group as the panel lists it: its header, and while open the  /// a sub-group as the panel lists it: its header, and while open the
  /// controls it shows
  public struct Listed: Equatable, Sendable {
    public let group: Group
    public let controls: [Control]
    public let open: Bool

    /// the list's rows: the header, and one per control while open
    public var rows: Int { 1 + (open ? controls.count : 0) }

    /// the sub-group with its first `count` controls only, as the list
    /// has them while it fills
    public func prefix(_ count: Int) -> Listed {
      Listed(group: group, controls: Array(controls.prefix(count)), open: open)
    }
  }

  /// the sub-groups listed, in order. `visible`: a control is shown, or
  /// grayed with Show Hidden Settings. a sub-group with none is left out
  public static func listed(visible: (Control) -> Bool, open: (Group) -> Bool,
                            controls: [Control] = inPanel) -> [Listed] {
    Group.allCases.compactMap { group in
      let shown = controls.filter { $0.group == group && visible($0) }
      return shown.isEmpty ? nil : Listed(group: group, controls: shown, open: open(group))
    }
  }
}

extension Adjust.Control {
  /// drawn by a view of its own rather than as a setting's row: the
  /// switch in Film's header, and the stock and development menus, which
  /// list what the data pack has (StockPickers)
  public var ownControl: Bool {
    switch self {
    case .film, .filmStock, .paper, .filmFormat, .filmDevelopment, .paperDevelopment: true
    default: false
    }
  }

  /// by its id ("whiteBalancePreset") or its label ("Exposure")
  public static func named(_ name: String) -> Self? {
    Self(rawValue: name) ?? allCases.first { $0.label.localizedCaseInsensitiveCompare(name) == .orderedSame }
  }
}

/// whether each of Adjust's sub-groups is open: as the user left it,
/// across images, open at first
public enum AdjustSection {
  public static func key(_ group: Adjust.Group) -> String { "adjustOpen.\(group.rawValue)" }

  public static func load(_ group: Adjust.Group, from defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: key(group)) as? Bool ?? true
  }

  public static func save(_ group: Adjust.Group, open: Bool, to defaults: UserDefaults = .standard) {
    defaults.set(open, forKey: key(group))
  }
}

// MARK: search and reset (A7)

extension Adjust.Group {
  /// the sub-group as the search and the list know it: "adjust.light"
  public var id: String { "adjust.\(rawValue)" }
}

extension Adjust {
  /// what a search result opens in the panel: a sub-group, and one of
  /// its controls or none for the sub-group itself
  public struct Target: Equatable, Sendable {
    public let group: Group
    public let control: Control?

    public init(group: Group, control: Control?) {
      self.group = group
      self.control = control
    }
  }

  /// the panel's place a search result names, by its module ("adjust.light")
  /// and setting (a control's id); nil for a module's result
  public static func target(module: String, setting: String?) -> Target? {
    guard module.hasPrefix("adjust."), let group = Group(rawValue: String(module.dropFirst("adjust.".count)))
    else { return nil }
    guard let setting else { return Target(group: group, control: nil) }
    guard let control = Control(rawValue: setting), control.group == group else { return nil }
    return Target(group: group, control: control)
  }

  /// the panel's sub-groups as the search looks in them, ahead of the
  /// modules: each control with why it is hidden, the sub-group by its
  /// name while it is listed. Film's switch is its header, found as the
  /// sub-group
  public static func searchEntries(showHidden: Bool, controls: [Control] = inPanel,
                                   visibility: (Control) -> ParamRules.Visibility?) -> [InspectorSearch.Entry] {
    Group.allCases.map { group in
      let mine = controls.filter { $0.group == group }
      let seen = mine.map { ($0, visibility($0)) }
      let settings = seen.compactMap { control, v -> InspectorSearch.Setting? in
        guard control != .film else { return nil }
        switch v {
        case .shown: return InspectorSearch.Setting(name: control.rawValue, label: control.label)
        case .hidden(let why): return InspectorSearch.Setting(name: control.rawValue, label: control.label, hidden: why)
        case .never, nil: return nil
        }
      }
      // listed as Adjust.listed lists it
      let listed = seen.contains { _, v in
        switch v {
        case .shown: true
        case .hidden: showHidden
        case .never, nil: false
        }
      }
      return InspectorSearch.Entry(id: group.id, name: "Adjust › \(group.title)", searchable: group.title,
                                   settings: settings, nameCounts: listed, leads: true)
    }
  }

  /// what a control's part of its sub-group's reset sets back
  public enum Owned: Equatable, Sendable {
    /// every setting of the module
    case module
    case fields([String])
    /// the control's end of the curve after film (FilmLevels)
    case filmLevel
    case nothing
  }

  /// white balance's controls own the whole module: its preset and
  /// multipliers are one choice, which darktable's own reset sets back
  /// together. Film's switch owns nothing: a reset sets back values, as
  /// Lightroom's does, and keeps switches as they are. the film and paper
  /// menus own what a choice in them sets (SpektrafilmPack.choose), so
  /// that the film set back is not left scanned as a slide was. the others
  /// own their parameter under the tone mapper on
  public static func owned(by control: Control, toneMapper: ToneMapper?) -> Owned {
    switch control {
    case .whiteBalancePreset, .temperature, .tint: return .module
    case .film: return .nothing
    case .whites where toneMapper == .film, .blacks where toneMapper == .film: return .filmLevel
    case .filmStock:
      return .fields(["film_hash", "development_min", "scan_film", "scan_black_correction", "scan_white_correction",
                      "print_development_min"])
    case .paper: return .fields(["paper_hash", "scan_film", "print_development_min"])
    case .grain: return .fields(["grain_on", "grain_amount"])
    case .whites where toneMapper == .agx:
      let f = AgxEnd.fields(.white)
      return .fields([f.end, f.power])
    case .blacks where toneMapper == .agx:
      let f = AgxEnd.fields(.black)
      return .fields([f.end, f.power])
    default: return backing(of: control, toneMapper: toneMapper)?.field.map { .fields([$0]) } ?? .nothing
    }
  }

  /// the settings a reset of `fields` of `op` sets: each off its starting
  /// value back to it, with what darktable moves along (ToneRange), in
  /// turn. `values` are the module's now
  public static func resetting(_ fields: [String], of op: String, values: [String: Double],
                               starting: (String) -> Double) -> [String: Double] {
    var values = values
    var change: [String: Double] = [:]
    for name in fields {
      let to = starting(name)
      guard let now = values[name], now != to else { continue }
      for (moved, value) in ToneRange.moving(name, of: op, to: to, values: values) ?? [name: to] {
        values[moved] = value
        change[moved] = value
      }
    }
    return change
  }
}

/// a slider whose middle is a value inside its span rather than the span's
/// middle: the left half runs from the span's start to it, the right half
/// on to the span's end, each linear. positions run -1...1, 0 at the center
public struct CenteredSlider: Sendable, Equatable {
  public let center: Double

  public init(center: Double) {
    self.center = center
  }

  private func middle(_ span: ClosedRange<Double>) -> Double {
    min(max(center, span.lowerBound), span.upperBound)
  }

  public func position(of value: Double, in span: ClosedRange<Double>) -> Double {
    let c = middle(span)
    let half = value >= c ? span.upperBound - c : c - span.lowerBound
    return half > 0 ? min(max((value - c) / half, -1), 1) : 0
  }

  public func value(at position: Double, in span: ClosedRange<Double>) -> Double {
    let c = middle(span)
    return c + position * (position >= 0 ? span.upperBound - c : c - span.lowerBound)
  }
}

extension Adjust {
  /// Whites and Blacks under AgX, as Lightroom's (F77, F80: a deliberate
  /// departure from darktable the user approved; the module's rows keep
  /// darktable's). darktable's white relative exposure, with the pivot
  /// held, moved the ARW's top 1% by under 1 level from 5 to 13 EV, and its
  /// black relative exposure its darkest 1% by 3 levels from -10 to -20 EV:
  /// the curve keeps its slope in EV whatever the range (agx.c:907-908), so
  /// an end matters only once it nears the image's own tones. each control
  /// has two halves, each leaving the pivot and its slope, so the midtones
  /// stay. one brings its end toward the pivot, held at its exposure, in
  /// steps even in 1 / |end - pivot|: Whites' "+" to 1 EV over it, which
  /// brightens the top, and Blacks' "-" to 4 EV under it, which crushes
  /// the shadows. the other softens the curve's end, its power down to 0.5
  /// in even steps of its logarithm (in even steps of the power, the first
  /// half moved the top 2 levels, the second 13): Whites' "-" the
  /// shoulder, which rolls the top off sooner and darkens it, and Blacks'
  /// "+" the toe, which lifts the shadows. positions run -1...1
  public struct AgxEnd: Sendable, Equatable {
    public enum Side: Sendable, Equatable { case white, black }

    public let side: Side
    /// the image's defaults, which 0 is
    let end0: Double
    let power0: Double

    public init(_ side: Side, end: Double, power: Double) {
      self.side = side
      end0 = end
      power0 = power
    }

    /// the scene exposure of the range's end, and the power of the curve
    /// there (agx.c:107-108, :124-126)
    public static func fields(_ side: Side) -> (end: String, power: String) {
      switch side {
      case .white: ("range_white_relative_ev", "curve_shoulder_power")
      case .black: ("range_black_relative_ev", "curve_toe_power")
      }
    }

    public var endField: String { Self.fields(side).end }
    public var powerField: String { Self.fields(side).power }

    /// at full reach, the end this many EV from the pivot. measured on the
    /// ARW: Whites at 1 EV clipped 9.2%, Blacks at 4 EV crushed 7.6%
    private var nearest: Double { side == .white ? 1 : 4 }
    /// at full reach, the curve's power at its end
    static let softest = 0.5
    /// the sign of the positions that bring the end toward the pivot
    private var toward: Double { side == .white ? 1 : -1 }

    /// the scene exposure the pivot sits at (agx.c:1127)
    private static func pivot(_ v: [String: Double]) -> Double {
      let black = v["range_black_relative_ev"] ?? -10, white = v["range_white_relative_ev"] ?? 6.5
      return black + (v["curve_pivot_x"] ?? 0) * (white - black)
    }

    public func position(_ values: [String: Double]) -> Double {
      let power = values[powerField] ?? power0
      if power < power0, power0 > Self.softest {
        return -toward * min(log(power0 / max(power, 1e-6)) / log(power0 / Self.softest), 1)
      }
      let pivot = Self.pivot(values)
      let d0 = toward * (end0 - pivot), d = toward * ((values[endField] ?? end0) - pivot)
      guard d0 > nearest, d < d0, d > 0 else { return 0 }
      return toward * min((1 / d - 1 / d0) / (1 / nearest - 1 / d0), 1)
    }

    /// what the control at `position` sets, the pivot held where the end
    /// moves (ToneRange). `values` are AgX's now
    public func setting(_ position: Double, values: [String: Double]) -> [String: Double] {
      // > 0 toward the pivot, < 0 softer
      let s = min(max(position, -1), 1) * toward
      var end = end0
      var power = power0
      if s < 0 {
        power = power0 * pow(min(Self.softest / power0, 1), -s)
      } else {
        let pivot = Self.pivot(values)
        let d0 = toward * (end0 - pivot)
        if d0 > nearest { end = pivot + toward / (1 / d0 + s * (1 / nearest - 1 / d0)) }
      }
      var change = ToneRange.moving(endField, of: ToneMapper.agx.op, to: end, values: values) ?? [endField: end]
      change[powerField] = power
      return change
    }
  }
}
