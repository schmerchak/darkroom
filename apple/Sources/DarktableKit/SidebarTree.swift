import Foundation

/// a section of the sidebar, which can be collapsed: as the user left it, open
/// at first
public enum SidebarSection: String, CaseIterable, Sendable {
  case library, albums, folders, mac

  var key: String { "sidebarOpen.\(rawValue)" }

  public static func open(in defaults: UserDefaults = .standard) -> Set<SidebarSection> {
    Set(allCases.filter { defaults.object(forKey: $0.key) as? Bool ?? true })
  }
  public func save(open: Bool, to defaults: UserDefaults = .standard) { defaults.set(open, forKey: key) }
}
