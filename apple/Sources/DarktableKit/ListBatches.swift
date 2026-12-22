/// how far a list grows in one frame when it fills up a few rows at a
/// time. the inspector's List sizes every row it inserts on the main
/// thread, about 7 ms each: an image's modules inserted at once stalled it
/// 140-170 ms
public enum ListBatches {
  /// the count of items listed after the next frame, from `shown` listed
  /// now. `rows` is each item's rows (a module and, when open, its
  /// settings). whole items only, up to `budget` rows; an item over the
  /// budget by itself goes in alone, so the list always grows
  public static func next(after shown: Int, rows: [Int], budget: Int) -> Int {
    var end = shown
    var used = 0
    while end < rows.count, end == shown || used + rows[end] <= budget {
      used += rows[end]
      end += 1
    }
    return end
  }
}
