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

  /// what spektrafilm replaced, by an edit's history, for an edit made in an
  /// earlier launch: the view transforms that were on as it last went on, and
  /// are off now. the photo's own, which need not be the one darktable's
  /// workflow gives new photos; none, if none was on then
  public static func replaced(in history: [HistoryItem]) -> [String] {
    var on: [String: Bool] = [:], before: [String] = []
    var wereOn: Set<String> = [], lastOff: String?
    for item in history where item.instance == 0 && (item.op == film || replaced.contains(item.op)) {
      if item.op == film {
        if item.enabled, on[film] != true { before = replaced.filter { on[$0] == true } }
      } else if item.enabled {
        wereOn.insert(item.op)
      } else {
        lastOff = item.op
      }
      on[item.op] = item.enabled
    }
    guard on[film] == true else { return [] }
    // darktable's compressed history has the last state of each only
    if before.isEmpty, wereOn.isEmpty, let lastOff { return [lastOff] }
    return before.filter { on[$0] == false }.sorted()
  }

  /// the switch spektrafilm's data arriving completes, when spektrafilm is
  /// on: the view transforms that are on go off, remembered to come back
  public static func filmArrived(enabled: [String: Bool]) -> (others: [String: Bool], remembered: [String]) {
    guard enabled[film] == true else { return ([:], []) }
    return switching(film, on: true, enabled: enabled.merging([film: false]) { $1 }, remembered: [])
  }
}
