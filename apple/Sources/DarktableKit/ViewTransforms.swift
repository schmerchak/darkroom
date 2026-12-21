/// spektrafilm renders film and its print all the way to the display, so
/// it replaces the view transforms that would otherwise do that last step.
/// darktable leaves both on if asked, and the image is tone mapped twice;
/// here switching one kind on switches the other off, and spektrafilm,
/// switched off, brings back what it replaced
public enum ViewTransforms {
  public static let film = "spektrafilm"
  public static let replaced: Set<String> = ["sigmoid", "filmicrgb", "agx"]

  /// the modules to switch along with switching `op` on or off, given
  /// which are on now, and the view transforms to bring back when
  /// spektrafilm goes off. `remembered` is what spektrafilm replaced
  public static func switching(_ op: String, on: Bool, enabled: [String: Bool],
                               remembered: [String]) -> (others: [String: Bool], remembered: [String]) {
    guard enabled[op] != on else { return ([:], remembered) }
    if op == film {
      if on {
        let replacing = replaced.filter { enabled[$0] == true }.sorted()
        return (Dictionary(uniqueKeysWithValues: replacing.map { ($0, false) }), replacing)
      }
      return (Dictionary(uniqueKeysWithValues: remembered.map { ($0, true) }), [])
    }
    if on, replaced.contains(op), enabled[film] == true {
      return ([film: false], [])
    }
    return ([:], remembered)
  }
}
