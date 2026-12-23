/// the inspector's search: a flat list of what it found, as System
/// Settings lists its results, one line per module or setting. opening
/// the modules found instead cost the main thread 110-470 ms a keystroke
/// laying out their settings' rows
public enum InspectorSearch {
  public struct Setting: Sendable {
    /// the param's name
    public let name: String
    /// as the inspector labels it
    public let label: String
    /// why it is hidden now, nil when it is shown
    public let hidden: String?

    public init(name: String, label: String, hidden: String? = nil) {
      self.name = name
      self.label = label
      self.hidden = hidden
    }
  }

  /// a module instance, as the search sees it
  public struct Entry: Sendable {
    public let id: String
    /// as the inspector names it: "Exposure 2", or the name it was given
    public let name: String
    /// what its name is searched in: a given name and the module's
    public let searchable: String
    public let settings: [Setting]
    /// false for a module with nothing to show, which is not offered for
    /// its name
    public let nameCounts: Bool
    /// why the whole module is hidden (HiddenModules), nil when it is not:
    /// it is still found, marked
    public let hidden: String?
    /// found ahead of the modules within a fit: the Adjust panel's
    /// controls, the everyday edits (design-adjust.md 1)
    public let leads: Bool

    public init(id: String, name: String, searchable: String? = nil, settings: [Setting],
                nameCounts: Bool = true, hidden: String? = nil, leads: Bool = false) {
      self.id = id
      self.name = name
      self.searchable = searchable ?? name
      self.settings = settings
      self.nameCounts = nameCounts
      self.hidden = hidden
      self.leads = leads
    }
  }

  /// one line of the list: a module, or one of its settings
  public struct Result: Hashable, Sendable, Identifiable {
    public let module: String
    public let moduleName: String
    /// the param's name; nil for the module itself
    public let setting: String?
    public let settingLabel: String?
    /// why the setting, or the module, is hidden now
    public let reason: String?

    public var id: String { "\(module)/\(setting ?? "")" }
    /// "Exposure › Compensate exposure bias", or "Exposure"
    public var title: String { settingLabel.map { "\(moduleName) › \($0)" } ?? moduleName }
  }

  /// where the search text was found in a name
  public enum Fit: Int, Comparable, Sendable {
    /// at the start of a word, as System Settings matches
    case wordStart
    /// inside one, as darktable's own search matches: "light" in
    /// Highlights
    case inside

    public static func < (a: Fit, b: Fit) -> Bool { a.rawValue < b.rawValue }
  }

  /// the best fit of `filter` in `text`, ignoring case and accents
  public static func fit(_ filter: String, in text: String) -> Fit? {
    var from = text.startIndex
    var found = false
    while let r = text.range(of: filter, options: [.caseInsensitive, .diacriticInsensitive],
                             range: from..<text.endIndex) {
      if r.lowerBound == text.startIndex || !text[text.index(before: r.lowerBound)].isLetter {
        return .wordStart
      }
      found = true
      from = text.index(after: r.lowerBound)
    }
    return found ? .inside : nil
  }

  /// what `filter` finds, best first: what is shown before what is hidden
  /// (a hidden control that leads is still one that can't be used now),
  /// then word starts before matches inside a word, then what leads, then
  /// modules before settings, then in the order of `entries`
  public static func results(_ filter: String, in entries: [Entry]) -> [Result] {
    guard !filter.isEmpty else { return [] }
    var ranked: [(key: (Int, Int, Int, Int, Int), result: Result)] = []
    for entry in entries {
      let lead = entry.leads ? 0 : 1
      if entry.nameCounts, let fit = fit(filter, in: entry.searchable) {
        ranked.append(((entry.hidden == nil ? 0 : 1, fit.rawValue, lead, 0, ranked.count),
                       Result(module: entry.id, moduleName: entry.name, setting: nil, settingLabel: nil,
                              reason: entry.hidden)))
      }
      for (setting, label) in zip(entry.settings, distinctLabels(entry.settings)) {
        guard let fit = fit(filter, in: label) else { continue }
        let reason = setting.hidden ?? entry.hidden
        ranked.append(((reason == nil ? 0 : 1, fit.rawValue, lead, 1, ranked.count),
                       Result(module: entry.id, moduleName: entry.name, setting: setting.name,
                              settingLabel: label, reason: reason)))
      }
    }
    return ranked.sorted { $0.key < $1.key }.map(\.result)
  }

  /// the settings' labels, told apart where a module has two alike:
  /// split-toning's two "Saturation"s are shadow_saturation and
  /// highlight_saturation, so "Saturation (shadow)" and "Saturation
  /// (highlight)", from the words of the param's name the label lacks
  public static func distinctLabels(_ settings: [Setting]) -> [String] {
    var counts: [String: Int] = [:]
    for s in settings { counts[s.label.lowercased(), default: 0] += 1 }
    return settings.map { s in
      guard counts[s.label.lowercased(), default: 0] > 1 else { return s.label }
      let said = Set(s.label.lowercased().split { !$0.isLetter && !$0.isNumber })
      // "midtones" is said by "Mid-tones"; a letter is an abbreviation
      // (shadows_H is the shadows' hue)
      let run = String(s.label.lowercased().filter { $0.isLetter || $0.isNumber })
      let rest = s.name.lowercased().split(separator: "_")
        .filter { $0.count > 1 && !said.contains($0) && !($0.count >= 4 && run.contains($0)) }
      return rest.isEmpty ? s.label : "\(s.label) (\(rest.joined(separator: " ")))"
    }
  }

  /// the selection after an arrow key: the first or last line when there
  /// is none, and no further than the ends
  public static func move(_ selected: String?, by step: Int, in ids: [String]) -> String? {
    guard !ids.isEmpty else { return nil }
    guard let selected, let i = ids.firstIndex(of: selected) else { return step > 0 ? ids.first : ids.last }
    return ids[min(max(i + step, 0), ids.count - 1)]
  }
}
