/// a module header's disclosure and trailing controls in the inspector
public enum ModuleHeader {
  /// the header's trailing controls, leading to trailing, each in a slot
  /// of its own that stays when its control hides. the instance menu,
  /// always there, takes the trailing edge, so that at rest, with the
  /// chevron hidden, the last icon still lies on the margin. reset, shown
  /// only when there is something to reset, sits next to it, and the
  /// chevron, shown on hover, innermost
  public enum Slot: CaseIterable, Sendable { case disclosure, reset, more }

  /// a slot's width, in points: room for a borderless icon button
  public static let slotWidth = 22.0
  /// between the slots, in points
  public static let spacing = 2.0
  /// the instance menu's ellipsis.circle, in points, as drawn in its slot
  public static let instanceIconWidth = 13.0
  /// how far the slots reach past the rows' trailing margin: the icon's
  /// ink, not its hover fill, meets the margin, as the menus' and the
  /// sliders' edges below do and the checkbox does on the leading side
  public static let trailingOverhang = (slotWidth - instanceIconWidth) / 2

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
