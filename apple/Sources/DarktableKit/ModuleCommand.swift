/// what can be done with a module as a whole: the one definition behind
/// its header's context menu and the menu bar's Module menu
public enum ModuleCommand: CaseIterable, Sendable {
  case newInstance, duplicate, rename, moveUp, moveDown, reset, delete, favorite, hide

  /// as the menus list them, a divider between the groups
  public static let groups: [[ModuleCommand]] = [
    [.newInstance, .duplicate, .rename], [.moveUp, .moveDown], [.reset, .delete], [.favorite, .hide],
  ]

  /// the module a menu is for
  public struct Subject: Equatable, Sendable {
    /// the instance's name in title case, as its undo steps have it
    public var title: String
    /// the module's: favorites and hiding take every instance
    public var module: String
    public var canMultiInstance: Bool
    /// up the list is later in the pipe
    public var canMoveUp: Bool
    public var canMoveDown: Bool
    public var instances: Int
    public var atDefaults: Bool
    public var favorite: Bool
    public var hidden: Bool
    /// an instance change is still being applied, or the sheet that
    /// renames one is up
    public var busy = false
    /// the modules are out of sight: another mode is on, or none
    public var covered = false

    public init(title: String, module: String, canMultiInstance: Bool, canMoveUp: Bool, canMoveDown: Bool,
                instances: Int, atDefaults: Bool, favorite: Bool, hidden: Bool, busy: Bool = false,
                covered: Bool = false) {
      self.title = title
      self.module = module
      self.canMultiInstance = canMultiInstance
      self.canMoveUp = canMoveUp
      self.canMoveDown = canMoveDown
      self.instances = instances
      self.atDefaults = atDefaults
      self.favorite = favorite
      self.hidden = hidden
      self.busy = busy
      self.covered = covered
    }
  }

  public enum Menu: Sendable {
    /// opened on the module's header, which says which module it is
    case context
    /// away from the module, so each command names it
    case menuBar
  }

  /// in the menu bar as the undo steps are named; nil: no module has the
  /// focus
  public func title(_ subject: Subject?, in menu: Menu) -> String {
    let favorite = subject?.favorite == true, hidden = subject?.hidden == true
    if menu == .context {
      return switch self {
      case .newInstance: "New Instance"
      case .duplicate: "Duplicate"
      case .rename: "Rename…"
      case .moveUp: "Move Up"
      case .moveDown: "Move Down"
      case .reset: "Reset"
      case .delete: "Delete"
      case .favorite: favorite ? "Remove from Favorites" : "Add to Favorites"
      case .hide: hidden ? "Show Module" : "Hide Module"
      }
    }
    // "New Module Instance" would read as the name of a module
    guard subject != nil || self != .newInstance else { return "New Instance" }
    let name = subject?.title ?? "Module", module = subject?.module ?? "Module"
    return switch self {
    case .newInstance: "New \(name) Instance"
    case .duplicate: "Duplicate \(name)"
    case .rename: "Rename \(name)…"
    case .moveUp: "Move \(name) Up"
    case .moveDown: "Move \(name) Down"
    case .reset: "Reset \(name)"
    case .delete: "Delete \(name)"
    case .favorite: favorite ? "Remove \(module) from Favorites" : "Add \(module) to Favorites"
    case .hide: "\(hidden ? "Show" : "Hide") \(module)"
    }
  }

  /// what a menu lists: the menu bar all of it, with what does not apply
  /// grayed, and a context menu only what applies, as the HIG has each. no
  /// group is empty, so that a divider goes between every two
  public static func groups(for subject: Subject?, in menu: Menu) -> [[ModuleCommand]] {
    guard menu == .context else { return groups }
    return groups.map { $0.filter { $0.isEnabled(subject) } }.filter { !$0.isEmpty }
  }

  public func isEnabled(_ subject: Subject?) -> Bool {
    guard let s = subject, !s.covered else { return false }
    return switch self {
    case .newInstance, .duplicate: !s.busy && s.canMultiInstance
    case .rename: !s.busy
    case .moveUp: !s.busy && s.canMoveUp
    case .moveDown: !s.busy && s.canMoveDown
    case .reset: !s.busy && !s.atDefaults
    case .delete: !s.busy && s.instances > 1
    case .favorite, .hide: true
    }
  }
}
