/// a module header's disclosure and trailing controls in the inspector
public enum ModuleHeader {
  /// the header's trailing controls, leading to trailing, each in a slot
  /// of its own that stays when its control hides: reset, then the
  /// disclosure on the trailing edge, where a Mac sidebar's is. both show
  /// on hover only. the instance menu is the header's context menu
  /// (right-click or Control-click), as the user asked (F85)
  public enum Slot: CaseIterable, Sendable { case reset, disclosure }

  /// a slot's width, in points: room for a borderless icon button
  public static let slotWidth = 22.0
  /// between the slots, in points
  public static let spacing = 2.0
  /// all the slots together
  public static let slotsWidth = slotWidth * Double(Slot.allCases.count) + spacing * Double(Slot.allCases.count - 1)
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

  /// the focused module's header (ModuleFocus): a gray fill, black in the
  /// light appearance and white in the dark, as an unemphasized selected
  /// row's but fainter, so that the slots' hover fill still shows on it
  /// and the readable secondary color keeps its 4.5:1 (ReadableColors)
  ///
  /// stronger in the dark, where the panel below an open module is as
  /// light as 0.05 (PanelStyle): the header read as the panel's first row
  public static func focusedAlpha(dark: Bool) -> Double { dark ? 0.08 : 0.05 }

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

  /// the modifier keys held for a click on a header's name
  public struct ClickModifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let option = Self(rawValue: 1)
    public static let control = Self(rawValue: 2)
    public static let command = Self(rawValue: 4)
    public static let shift = Self(rawValue: 8)
  }

  public enum NameClick: Equatable, Sendable {
    /// open or close the header, with `all` every listed module as well
    case toggle(all: Bool)
  }

  /// what a click on a header's name does: what a click on its chevron
  /// does, Option for every module. nothing with Control: that click is
  /// the context menu's, as a right-click is
  public static func nameClick(_ modifiers: ClickModifiers) -> NameClick? {
    modifiers.contains(.control) ? nil : .toggle(all: modifiers.contains(.option))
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
