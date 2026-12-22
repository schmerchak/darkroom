import Foundation

/// what the window shows around the image. the inspector is a preference
/// kept across launches; the interface as a whole is hidden only for a
/// while, to see the image alone, and comes back with the next launch.
/// hiding it all leaves the inspector's preference alone, so that showing
/// it all again brings back what was there
public struct ChromeVisibility: Equatable, Sendable {
  /// the inspector shown, a bool in the user's defaults
  public static let inspectorKey = "showInspector"

  /// the inspector, when the interface is shown
  public private(set) var inspectorShown: Bool
  /// the toolbar, the inspector and what floats over the canvas are hidden
  public private(set) var allHidden = false

  public init(inspectorShown: Bool = true) {
    self.inspectorShown = inspectorShown
  }

  public var inspectorPresented: Bool { inspectorShown && !allHidden }
  public var toolbarShown: Bool { !allHidden }
  /// the render stats and the export's progress
  public var overlaysShown: Bool { !allHidden }

  /// View menu titles, toggling pairs as Show Toolbar / Hide Toolbar
  public var inspectorTitle: String { inspectorPresented ? "Hide Inspector" : "Show Inspector" }
  public var allTitle: String { allHidden ? "Show Interface" : "Hide Interface" }

  /// Show Inspector while everything is hidden brings everything back,
  /// with the inspector: it would make no sense alone beside an image
  /// without its toolbar
  public mutating func toggleInspector() {
    if allHidden {
      allHidden = false
      inspectorShown = true
    } else {
      inspectorShown.toggle()
    }
  }

  /// the inspector was opened or closed by its own means, as dragging its
  /// edge closes it
  public mutating func setInspector(_ shown: Bool) {
    if shown { allHidden = false }
    inspectorShown = shown
  }

  public mutating func toggleAll() { allHidden.toggle() }

  /// something in the inspector is asked for, as Edit > Find does
  public mutating func revealInspector() { setInspector(true) }

  /// Esc: shows everything that was hidden; false when nothing was, so
  /// that the key goes on to whatever else it does
  public mutating func escape() -> Bool {
    guard allHidden else { return false }
    allHidden = false
    return true
  }

  public static func load(from defaults: UserDefaults = .standard) -> ChromeVisibility {
    ChromeVisibility(inspectorShown: defaults.object(forKey: inspectorKey) as? Bool ?? true)
  }

  /// only the inspector's preference: the rest is not remembered
  public func save(to defaults: UserDefaults = .standard) {
    defaults.set(inspectorShown, forKey: Self.inspectorKey)
  }
}
