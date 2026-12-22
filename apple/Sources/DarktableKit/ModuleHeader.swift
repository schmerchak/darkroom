/// a module header's disclosure and trailing controls in the inspector
public enum ModuleHeader {
  /// the header's trailing controls, leading to trailing, each in a slot
  /// of its own that stays when its control hides: the disclosure takes
  /// the trailing edge, where a Mac sidebar puts a section's; the instance
  /// menu, always there, sits next to it; reset, shown only when there is
  /// something to reset, is innermost, nearest the name it acts on
  public enum Slot: CaseIterable, Sendable { case reset, more, disclosure }

  /// a slot's width, in points: room for a borderless icon button
  public static let slotWidth = 22.0
  /// between the slots, in points
  public static let spacing = 2.0

  /// the disclosure shows while the pointer is over the header's row, as a
  /// Mac sidebar's section chevrons do, and while it has the keyboard
  /// focus. hidden, it keeps its slot and VoiceOver still reaches it.
  /// `highlighted`: the button itself is hovered or pressed; the row's
  /// hover ends while a press is tracked
  public static func disclosureShown(rowHovered: Bool, focused: Bool, highlighted: Bool = false) -> Bool {
    rowHovered || focused || highlighted
  }

  /// the open modules once `id` is opened or closed by its disclosure.
  /// with `all` (Option-click, Option-arrow) every listed module goes the
  /// same way; modules not listed now keep their state
  public static func expanded(_ expanded: Set<String>, setting id: String, open: Bool, listed: [String],
                              all: Bool) -> Set<String> {
    let ids = all ? Set(listed).union([id]) : [id]
    return open ? expanded.union(ids) : expanded.subtracting(ids)
  }
}
