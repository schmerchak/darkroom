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

    /// open while searching: a setting was found, so it is in view.
    /// only the first few are, see limitOpen
    public internal(set) var expands: Bool
    public var showsEverything: Bool { byName }
    public func shows(_ name: String) -> Bool { byName || settings.contains(name) }
  }

  /// nil when the module is not found. `settings` are (param name, label as
  /// shown); `nameCounts` is false for a module with nothing to show
  public static func match(_ filter: String, module: String, settings: [(String, String)],
                           nameCounts: Bool = true) -> Match? {
    guard !filter.isEmpty else { return nil }
    let byName = nameCounts && atWordStart(filter, in: module)
    let found = Set(settings.filter { atWordStart(filter, in: $0.1) }.map(\.0))
    return byName || !found.isEmpty ? Match(byName: byName, settings: found, expands: !found.isEmpty) : nil
  }

  /// how many modules a search opens. each opened module inserts its
  /// settings' rows into the list, and the main thread sizes every one: a
  /// search that opened 15 took over 200 ms a keystroke
  public static let maxOpen = 3

  /// leaves open only maxOpen of the modules found: those in use (`active`)
  /// first, then those found by name, then in list order
  public static func limitOpen(_ matches: inout [Match?], active: [Bool]) {
    let candidates = matches.indices.filter { matches[$0]?.expands == true }
    let named = matches.map { $0?.byName == true }
    let rank = { (i: Int) in (active[i] ? 0 : 2) + (named[i] ? 0 : 1) }
    let kept = Set(candidates.sorted { (rank($0), $0) < (rank($1), $1) }.prefix(maxOpen))
    for i in candidates where !kept.contains(i) { matches[i]?.expands = false }
  }

  /// the text has `filter` at the start of one of its words, ignoring case
  /// and accents, as System Settings' search finds a setting: inside a
  /// word, one or two letters matched most of darktable's settings
  public static func atWordStart(_ filter: String, in text: String) -> Bool {
    var from = text.startIndex
    while let r = text.range(of: filter, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
      if r.lowerBound == text.startIndex || !text[text.index(before: r.lowerBound)].isLetter { return true }
      from = text.index(after: r.lowerBound)
    }
    return false
  }
}
