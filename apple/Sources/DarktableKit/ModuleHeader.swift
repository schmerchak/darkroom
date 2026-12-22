/// a module header's disclosure and trailing controls in the inspector
public enum ModuleHeader {
  /// the header's trailing controls, leading to trailing, each in a slot
  /// of its own that stays when its control hides: reset, the instance
  /// menu, then the disclosure on the trailing edge, where a Mac
  /// sidebar's is. the chevron and reset show on hover only, so at rest
  /// the menu sits a slot in from the margin
  public enum Slot: CaseIterable, Sendable { case reset, more, disclosure }

  /// a slot's width, in points: room for a borderless icon button
  public static let slotWidth = 22.0
  /// between the slots, in points
  public static let spacing = 2.0
  /// the disclosure's chevron as drawn in its slot, in points: its ink is
  /// 5.5 pt wide collapsed and 9.5 pt turned down, so 8 puts the one
  /// 0.5 pt inside the margin and the other 0.5 pt past it
  public static let chevronIconWidth = 8.0
  /// how far the slots reach past the rows' trailing margin: the
  /// chevron's ink, not its hover fill, meets the margin, as the menus'
  /// and the sliders' edges below do and the checkbox does on the leading
  /// side
  public static let trailingOverhang = (slotWidth - chevronIconWidth) / 2

  /// the module's switch, a checkbox, in points, and the gap between it
  /// and the name
  public static let switchWidth = 16.0
  public static let nameSpacing = 6.0
  /// how far an open module's settings are indented, as an outline
  /// indents its children: they start at the module's name. a disclosure
  /// among them indents its own by the same step again
  public static let settingsIndent = switchWidth + nameSpacing

  /// the disclosure shows while the pointer is over the header's row, as a
  /// Mac sidebar's section chevrons do, and while it has the keyboard
  /// focus. hidden, it keeps its slot and VoiceOver still reaches it.
  /// `highlighted`: the button itself is hovered or pressed; the row's
  /// hover ends while a press is tracked
  public static func disclosureShown(rowHovered: Bool, focused: Bool, highlighted: Bool = false) -> Bool {
    rowHovered || focused || highlighted
  }

  /// the reset arrow shows as the disclosure does, and only while the
  /// module has something to reset. hidden, it keeps its slot
  public static func resetShown(modified: Bool, rowHovered: Bool, focused: Bool,
                                highlighted: Bool = false) -> Bool {
    modified && disclosureShown(rowHovered: rowHovered, focused: focused, highlighted: highlighted)
  }

  /// the module's name as VoiceOver reads it: the dot after a modified
  /// module's name is drawn only
  public static func spokenName(_ name: String, modified: Bool) -> String {
    modified ? "\(name), modified" : name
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
