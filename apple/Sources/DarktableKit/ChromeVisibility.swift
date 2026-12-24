import Foundation

/// what the inspector is for, one at a time, in the order of the toolbar's
/// group and the View menu. no mode is Preview: just the photo
public enum InspectorMode: String, CaseIterable, Sendable {
  case adjust, crop, modules, info

  public var title: String {
    switch self {
    case .adjust: "Adjust"
    case .crop: "Crop"
    case .modules: "Modules"
    case .info: "Info"
    }
  }

  /// its plain key: E, R and I are Lightroom's for Edit, Crop and Info
  public var key: Character {
    switch self {
    case .adjust: "e"
    case .crop: "r"
    case .modules: "m"
    case .info: "i"
    }
  }

  public var symbol: String {
    switch self {
    case .adjust: "slider.horizontal.3"
    case .crop: "crop"
    case .modules: "plyometric.box"
    case .info: "info.circle"
    }
  }

  /// the mode that shows a search result
  public static func holding(module: String, setting: String?) -> InspectorMode {
    Adjust.target(module: module, setting: setting) == nil ? .modules : .adjust
  }
}

/// what the window shows around the image: the inspector while a mode is
/// on, and the interface as a whole, hidden for a while to see the image
/// alone. a launch starts in Preview; the last mode but crop is kept, for
/// Show Inspector, and whether the sidebar and the filmstrip were open
public struct ChromeVisibility: Equatable, Sendable {
  /// the last mode but crop, by name in the user's defaults
  public static let panelKey = "inspectorPanel"
  /// what was stored when the inspector had a switch of its own
  private static let formerKey = "showInspector"

  /// nil: Preview
  public private(set) var mode: InspectorMode?
  /// the last mode but crop
  public private(set) var panel: InspectorMode
  /// what the inspector holds: the mode's pane, and in Preview still the
  /// last one's, which slides out with it
  public private(set) var pane: InspectorMode
  /// where crop was entered from
  private var cropFrom: InspectorMode?
  /// the toolbar, the inspector and what floats over the canvas are hidden
  public private(set) var allHidden = false
  /// the library's grid is in the photo's place. the rest is as it was left,
  /// for when a photo is opened from it
  public private(set) var grid = false

  public static let sidebarKey = "showSidebar", filmstripKey = "showFilmstrip"
  /// the library's sidebar and the filmstrip, in every mode as they were left
  public private(set) var sidebar: Bool
  public private(set) var filmstrip: Bool

  public init(panel: InspectorMode = .adjust, sidebar: Bool = true, filmstrip: Bool = true, grid: Bool = false) {
    self.grid = grid
    self.panel = panel == .crop ? .adjust : panel
    pane = self.panel
    (self.sidebar, self.filmstrip) = (sidebar, filmstrip)
  }

  /// the grid is never without its surroundings
  public var interfaceHidden: Bool { allHidden && !grid }
  public var sidebarPresented: Bool { sidebar && !interfaceHidden }
  public var filmstripShown: Bool { filmstrip && !allHidden && !grid }
  public var sidebarTitle: String { sidebarPresented ? "Hide Sidebar" : "Show Sidebar" }
  public var filmstripTitle: String { filmstripShown ? "Hide Filmstrip" : "Show Filmstrip" }

  public var inspectorPresented: Bool { mode != nil && !allHidden && !grid }
  public var toolbarShown: Bool { !interfaceHidden }
  /// the bar under the canvas. crop mode has its own prompt there
  public var barShown: Bool { grid || mode != .crop && !allHidden }
  /// the render stats and the export's progress
  public var overlaysShown: Bool { !interfaceHidden }
  /// the mode that is on in sight
  public var shownMode: InspectorMode? { grid ? nil : mode }

  /// View menu titles, toggling pairs as Show Toolbar / Hide Toolbar
  public var inspectorTitle: String { inspectorPresented ? "Hide Inspector" : "Show Inspector" }
  public var allTitle: String { interfaceHidden ? "Show Interface" : "Hide Interface" }

  /// G: crop mode ends, as with Done
  public mutating func showGrid() {
    endCrop()
    grid = true
  }
  /// D, or a photo opened: as it was before the grid
  public mutating func showPhoto() { grid = false }

  private mutating func go(to mode: InspectorMode?) {
    if mode == .crop, self.mode != .crop { cropFrom = self.mode }
    if mode != .crop { cropFrom = nil }
    self.mode = mode
    guard let mode else { return }
    pane = mode
    if mode != .crop { panel = mode }
  }

  /// a mode's button or key: on, or off to Preview when it is on. with
  /// everything hidden nothing says which is on, so it shows the mode; but
  /// for crop, whose box does.
  /// in the grid it opens the photo in that mode
  public mutating func press(_ mode: InspectorMode) {
    if grid { return reveal(mode) }
    if mode == self.mode, !allHidden || mode == .crop { return go(to: nil) }
    reveal(mode)
  }

  /// Done and Cancel: back to where crop was entered from
  public mutating func endCrop() {
    if mode == .crop { go(to: cropFrom) }
  }

  /// between Preview and the last mode but crop. with everything
  /// hidden it brings everything back, in the mode that was on: the
  /// inspector would make no sense alone beside an image without its toolbar
  public mutating func toggleInspector() { setInspector(!inspectorPresented) }

  /// the inspector was opened or closed by its own means, as dragging its
  /// edge closes it
  public mutating func setInspector(_ shown: Bool) {
    if shown { reveal(mode ?? panel) } else { go(to: nil) }
  }

  /// in the grid it shows the photo alone
  public mutating func toggleAll() {
    allHidden = grid || !allHidden
    grid = false
  }

  /// with everything hidden, showing one brings the interface back, as the
  /// inspector does
  public mutating func setSidebar(_ shown: Bool) {
    if shown, !grid { allHidden = false }
    sidebar = shown
  }
  public mutating func setFilmstrip(_ shown: Bool) {
    if shown { allHidden = false }
    filmstrip = shown
  }

  /// something in a mode's pane is asked for, as a search result
  public mutating func reveal(_ mode: InspectorMode) {
    allHidden = false
    grid = false
    go(to: mode)
  }

  /// Edit > Find: the field is in Modules
  public mutating func revealSearch() { reveal(.modules) }

  /// Esc: shows everything that was hidden; false when nothing was, so
  /// that the key goes on to whatever else it does
  public mutating func escape() -> Bool {
    guard interfaceHidden else { return false }
    allHidden = false
    return true
  }

  public static func load(from defaults: UserDefaults = .standard, grid: Bool = false) -> ChromeVisibility {
    ChromeVisibility(panel: defaults.string(forKey: panelKey).flatMap(InspectorMode.init) ?? .adjust,
                     sidebar: defaults.object(forKey: sidebarKey) as? Bool ?? true, filmstrip: defaults.object(forKey: filmstripKey) as? Bool ?? true, grid: grid)
  }

  public func save(to defaults: UserDefaults = .standard) {
    // only a change: a default written tells every view that reads one
    if defaults.string(forKey: Self.panelKey) != panel.rawValue { defaults.set(panel.rawValue, forKey: Self.panelKey) }
    for (key, shown) in [(Self.sidebarKey, sidebar), (Self.filmstripKey, filmstrip)]
    where defaults.object(forKey: key) as? Bool != shown { defaults.set(shown, forKey: key) }
    if defaults.object(forKey: Self.formerKey) != nil { defaults.removeObject(forKey: Self.formerKey) }
  }
}
