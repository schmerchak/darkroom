/// how much of a list shows while it fills up a few rows a frame. the
/// inspector's List sizes every row it inserts on the main thread, about
/// 7 ms each: an image's modules inserted at once stalled it 140-170 ms,
/// and an open module with all its settings at once (Exposure) 65-70 ms
public enum ListBatches {
  public struct Shown: Equatable, Sendable {
    /// the items listed
    public var items: Int
    /// how many of the last item's rows after its first (a module's
    /// settings after its header) show; nil when all of them do
    public var partial: Int?

    public init(items: Int, partial: Int?) {
      self.items = items
      self.partial = partial
    }
  }

  /// what shows once `allowed` rows are in, in list order. `rows` is
  /// each item's rows: a module's header and, when open, its settings
  public static func shown(rows: [Int], allowed: Int) -> Shown {
    var left = allowed
    for (i, count) in rows.enumerated() {
      guard left > 0 else { return Shown(items: i, partial: nil) }
      if left < count { return Shown(items: i + 1, partial: left - 1) }
      left -= count
    }
    return Shown(items: rows.count, partial: nil)
  }

  /// the rows already allowed when a fill starts for `image`: where an
  /// earlier one for the same image stopped (the list was hidden before
  /// it was full), none for another image
  public static func start(allowed: Int, listedFor: Int, image: Int) -> Int {
    listedFor == image ? allowed : 0
  }
}
