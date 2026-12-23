import Foundation

/// modules the user hid from the inspector's list, by op, so every
/// instance of one. a preference kept per user, not an edit: it changes
/// nothing in the image and takes no undo
public enum HiddenModules {
  /// the hidden ops, a string array in the user's defaults
  public static let key = "hiddenModules"
  /// View > Show Hidden Modules
  public static let showKey = "showHiddenModules"
  /// how the search marks a hidden module and its settings
  public static let reason = "Hidden module"

  /// whether the list shows a module: if it is not hidden, View > Show
  /// Hidden Modules is on, or it is on or opened from the search
  /// (`pinned`). hiding never hides an edit that changes the image
  public static func listed(hidden: Bool, enabled: Bool, pinned: Bool, showHidden: Bool) -> Bool {
    !hidden || showHidden || enabled || pinned
  }

  public static func load(from defaults: UserDefaults = .standard) -> Set<String> {
    Set(defaults.stringArray(forKey: key) ?? [])
  }

  public static func save(_ ops: Set<String>, to defaults: UserDefaults = .standard) {
    defaults.set(ops.sorted(), forKey: key)
  }
}
