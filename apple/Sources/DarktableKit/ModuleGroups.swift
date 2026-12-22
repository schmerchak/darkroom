import Foundation

/// the inspector's list in three parts: the user's favorites on top, in
/// their order; the rest in pipe order; and the modules darktable gives no
/// on/off switch (hide_enable_button), which only set up the image, in a
/// group of their own at the bottom
public enum ModuleGroups {
  public enum Group: String, Sendable { case favorites, rest, pipeline }

  /// a module as the list sees it
  public struct Item: Equatable, Sendable {
    public var id: String
    public var op: String
    public var enabled: Bool
    /// darktable gives it an on/off switch
    public var canDisable: Bool
    /// not at its defaults: the header's modified dot
    public var modified = false
    /// the user hid it (HiddenModules)
    public var hidden = false
    /// opened from the search while off
    public var pinned = false
    /// switched off in the Active view a moment ago (Lingering)
    public var lingering = false

    public init(id: String, op: String, enabled: Bool, canDisable: Bool, modified: Bool = false,
                hidden: Bool = false, pinned: Bool = false, lingering: Bool = false) {
      self.id = id
      self.op = op
      self.enabled = enabled
      self.canDisable = canDisable
      self.modified = modified
      self.hidden = hidden
      self.pinned = pinned
      self.lingering = lingering
    }

    /// always on, with no switch. one without a switch that is off does
    /// not apply to the image (rawdenoise on a non-raw): it is not part of
    /// the image's setup
    var setsUpTheImage: Bool { !canDisable && enabled }
  }

  /// the listed modules' ids, each group in list order
  public struct Groups: Equatable, Sendable {
    public var favorites: [String]
    public var rest: [String]
    public var pipeline: [String]

    public init(favorites: [String] = [], rest: [String] = [], pipeline: [String] = []) {
      self.favorites = favorites
      self.rest = rest
      self.pipeline = pipeline
    }

    /// top down as listed: each group's modules only while it is open
    public func ordered(favoritesOpen: Bool = true, restOpen: Bool = true, pipelineOpen: Bool) -> [String] {
      (favoritesOpen ? favorites : []) + (restOpen ? rest : []) + (pipelineOpen ? pipeline : [])
    }

    public func group(of id: String) -> Group? {
      if favorites.contains(id) { return .favorites }
      if rest.contains(id) { return .rest }
      if pipeline.contains(id) { return .pipeline }
      return nil
    }
  }

  /// `items` in list order (the last applied first); `favorites` the
  /// favorite ops in the user's order. a favorite is listed even while
  /// off, with every instance of it together in its place, in list order.
  /// the user's choice wins over the pipeline group. the rest follows
  /// HiddenModules.listed, a lingering module counting as one opened from
  /// the search
  public static func partition(_ items: [Item], favorites: [String], showAll: Bool,
                               showHiddenModules: Bool) -> Groups {
    var groups = Groups()
    let rank = Dictionary(favorites.enumerated().map { ($1, $0) }) { first, _ in first }
    groups.favorites = items.enumerated()
      .compactMap { i, item in rank[item.op].map { (rank: $0, index: i, id: item.id) } }
      .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
      .map(\.id)
    for item in items where rank[item.op] == nil {
      if item.setsUpTheImage {
        groups.pipeline.append(item.id)
      } else if HiddenModules.listed(hidden: item.hidden, enabled: item.enabled, pinned: item.pinned || item.lingering,
                                     showAll: showAll, showHidden: showHiddenModules) {
        groups.rest.append(item.id)
      }
    }
    return groups
  }

  /// the group a module of `op` is listed in, if it is listed: as
  /// partition places it
  public static func group(op: String, enabled: Bool, canDisable: Bool, favorites: [String]) -> Group {
    if favorites.contains(op) { return .favorites }
    return Item(id: "", op: op, enabled: enabled, canDisable: canDisable).setsUpTheImage ? .pipeline : .rest
  }

  /// whether a module in the pipeline group is modified: the group then
  /// opens itself
  public static func pipelineModified(_ items: [Item], favorites: [String]) -> Bool {
    items.contains { $0.setsUpTheImage && $0.modified && !favorites.contains($0.op) }
  }

  /// modules switched off in the Active view: they stay listed, dimmed,
  /// until the view is switched or another image opens, as Mail keeps a
  /// message read under its Unread filter. switched on again meanwhile,
  /// they keep their place
  public struct Lingering: Equatable, Sendable {
    public private(set) var ids: Set<String> = []

    public init() {}

    public mutating func switched(_ id: String, on: Bool, showAll: Bool) {
      if !on && !showAll { ids.insert(id) }
    }

    public mutating func reset() {
      ids = []
    }
  }
}

/// the ops the user pinned to the top of the inspector, in their order. a
/// preference kept per user, by op, so every instance of a module follows
/// it; not an edit, so no undo
public enum Favorites {
  public static let key = "favoriteModules"
  /// a new user's: color calibration, the default workflow's tone mapper
  /// (scene-referred sigmoid, darktableconfig.xml.in
  /// plugins/darkroom/workflow) and local contrast. exposure, white
  /// balance and color balance rgb are in the Adjust panel
  /// (design-adjust.md, decision 3)
  public static let starter = ["channelmixerrgb", "sigmoid", "bilat"]
  /// the starter set before Adjust, which someone who used the app then
  /// keeps
  public static let earlierStarter = ["exposure", "temperature", "channelmixerrgb", "sigmoid", "colorbalancergb",
                                      "bilat"]

  /// the user's favorites. while the key has never been written, the
  /// starter set, or the earlier one for someone who used the app before
  /// it changed (`usedBefore`), written down so that it stays theirs. a
  /// user who removed every favorite keeps none
  public static func load(from defaults: UserDefaults = .standard, usedBefore: Bool) -> [String] {
    if defaults.object(forKey: key) != nil { return defaults.stringArray(forKey: key) ?? [] }
    let first = usedBefore ? earlierStarter : starter
    save(first, to: defaults)
    return first
  }

  /// whether the app ran before, from its defaults as they were when it
  /// started: any key at all, a window's frame included
  public static func usedBefore(_ domain: [String: Any]?) -> Bool {
    !(domain ?? [:]).isEmpty
  }

  public static func save(_ ops: [String], to defaults: UserDefaults = .standard) {
    defaults.set(ops, forKey: key)
  }

  /// at the end, below the others
  public static func adding(_ op: String, to favorites: [String]) -> [String] {
    favorites.contains(op) ? favorites : favorites + [op]
  }

  public static func removing(_ op: String, from favorites: [String]) -> [String] {
    favorites.filter { $0 != op }
  }

  /// a drag among the listed favorite rows, as List.onMove reports it:
  /// `rows` is each row's op, an op once per instance. the instances of
  /// an op move together, to where the first of them lands. favorites the
  /// image does not have keep their places
  public static func moving(_ favorites: [String], rows: [String], from: IndexSet, to: Int) -> [String] {
    let moved = from.filter { rows.indices.contains($0) }.map { rows[$0] }
    var after = rows.enumerated().filter { !from.contains($0.offset) }.map(\.element)
    let at = to - from.filter { $0 < to }.count
    after.insert(contentsOf: moved, at: min(max(at, 0), after.count))
    var seen = Set<String>()
    let order = after.filter { seen.insert($0).inserted }
    // the places the shown ops held, filled in their new order
    var next = order.makeIterator()
    return favorites.map { order.contains($0) ? next.next() ?? $0 : $0 }
  }

  /// `op` moved to `index` of the favorites
  public static func moving(_ op: String, to index: Int, in favorites: [String]) -> [String] {
    guard favorites.contains(op) else { return favorites }
    var result = favorites.filter { $0 != op }
    result.insert(op, at: min(max(index, 0), result.count))
    return result
  }
}

/// the Favorites and Modules groups' disclosures: open until the user
/// closes one, each remembered on its own. a search result in a closed
/// one opens it for this image, as PipelineSection's does
public enum GroupSection {
  public static func key(_ group: ModuleGroups.Group) -> String {
    switch group {
    case .favorites: "favoritesOpen"
    case .rest: "modulesOpen"
    case .pipeline: PipelineSection.key
    }
  }

  public static func load(_ group: ModuleGroups.Group, from defaults: UserDefaults = .standard) -> Bool {
    // the pipeline group starts closed (PipelineSection)
    defaults.object(forKey: key(group)) as? Bool ?? (group != .pipeline)
  }

  public static func save(_ group: ModuleGroups.Group, open: Bool, to defaults: UserDefaults = .standard) {
    defaults.set(open, forKey: key(group))
  }

  /// `override`: opened for this image by a search result
  public static func isOpen(stored: Bool, override: Bool?) -> Bool {
    override ?? stored
  }
}

/// the pipeline group's disclosure: closed until the user opens it, and
/// open by itself while one of its modules is modified
public enum PipelineSection {
  /// the user's open/closed choice
  public static let key = "imagePipelineOpen"

  /// `override`: the user's choice for this image, made while it had
  /// opened itself
  public static func isOpen(stored: Bool, modified: Bool, override: Bool?) -> Bool {
    override ?? (stored || modified)
  }

  /// the user opens or closes it. while it opened itself, the choice
  /// holds for this image only; otherwise it is stored
  public static func toggled(open: Bool, stored: Bool, modified: Bool) -> (stored: Bool, override: Bool?) {
    modified ? (stored, open) : (open, nil)
  }
}
