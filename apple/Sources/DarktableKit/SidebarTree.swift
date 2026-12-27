import Foundation

/// a section of the sidebar, which can be collapsed: as the user left it, open
/// at first
public enum SidebarSection: String, CaseIterable, Sendable {
  case library, ratings, date, albums, folders, mac

  var key: String { "sidebarOpen.\(rawValue)" }

  public static func open(in defaults: UserDefaults = .standard) -> Set<SidebarSection> {
    Set(allCases.filter { defaults.object(forKey: $0.key) as? Bool ?? true })
  }
  public func save(open: Bool, to defaults: UserDefaults = .standard) { defaults.set(open, forKey: key) }
}

/// a row of the sidebar with rows in it, or in another's: what the left and
/// right arrow keys go by, as in the Finder's list
public struct TreeRow<Row: Equatable>: Equatable {
  public enum Arrow: Sendable { case left, right }
  public enum Move: Equatable { case open, close, choose(Row), stay }
  /// it has a triangle
  let canOpen: Bool
  let isOpen: Bool
  let parent: Row?
  /// the first in it, once they are known
  let first: Row?

  public init(canOpen: Bool, isOpen: Bool, parent: Row?, first: Row?) {
    (self.canOpen, self.isOpen, self.parent, self.first) = (canOpen, isOpen, parent, first)
  }

  public func move(_ arrow: Arrow) -> Move {
    switch arrow {
    case .right where canOpen: isOpen ? first.map(Move.choose) ?? .stay : .open
    case .right: .stay
    case .left: canOpen && isOpen ? .close : parent.map(Move.choose) ?? .stay
    }
  }
}
