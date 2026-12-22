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
  /// spektrafilm goes off. `remembered` is what spektrafilm replaced.
  /// without its data (`filmUsable` false) spektrafilm renders no film, so
  /// the view transforms stay on: filmArrived(enabled:) completes the
  /// switch once the data is there
  public static func switching(_ op: String, on: Bool, enabled: [String: Bool],
                               remembered: [String],
                               filmUsable: Bool = true) -> (others: [String: Bool], remembered: [String]) {
    guard enabled[op] != on else { return ([:], remembered) }
    if op == film {
      if on {
        guard filmUsable else { return ([:], remembered) }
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

  /// the switch spektrafilm's data arriving completes, when spektrafilm is
  /// on: the view transforms that are on go off, remembered to come back
  public static func filmArrived(enabled: [String: Bool]) -> (others: [String: Bool], remembered: [String]) {
    guard enabled[film] == true else { return ([:], []) }
    return switching(film, on: true, enabled: enabled.merging([film: false]) { $1 }, remembered: [])
  }
}
