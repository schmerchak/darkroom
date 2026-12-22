/// the inspector's search: which modules it finds, which it opens, and
/// which of their settings it shows. opening every module found cost the
/// main thread 250-470 ms a keystroke laying out their rows, so a module
/// found only by its name stays closed until it is opened
public enum InspectorSearch {
  public struct Match: Equatable, Sendable {
    /// the module's name has the search text: all its settings are shown
    public let byName: Bool
    /// the settings, by param name, whose label has it
    public let settings: Set<String>

    /// open while searching: a setting was found, so it is in view
    public var expands: Bool { !settings.isEmpty }
    public var showsEverything: Bool { byName }
    public func shows(_ name: String) -> Bool { byName || settings.contains(name) }
  }

  /// nil when the module is not found. `settings` are (param name, label as
  /// shown); `nameCounts` is false for a module with nothing to show
  public static func match(_ filter: String, module: String, settings: [(String, String)],
                           nameCounts: Bool = true) -> Match? {
    guard !filter.isEmpty else { return nil }
    let byName = nameCounts && module.localizedCaseInsensitiveContains(filter)
    let found = Set(settings.filter { $0.1.localizedCaseInsensitiveContains(filter) }.map(\.0))
    return byName || !found.isEmpty ? Match(byName: byName, settings: found) : nil
  }
}
