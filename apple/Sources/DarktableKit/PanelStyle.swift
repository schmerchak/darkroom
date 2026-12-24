import AppKit

/// the inspector's panels: a group's settings in one rounded, slightly
/// raised rectangle under the group's title, as macOS 27's grouped forms
/// set them out. every panel's measures and colors are these. a Form's own
/// have no API: those marked so are measured on one, at the small control
/// size
public enum PanelStyle {
  /// the corner radius, in points: a grouped Form's
  public static let radius = 12.0
  /// above and below each setting, whatever its kind, in points: a grouped
  /// Form's. the defaults that have an API are far from it: 4 for a
  /// sidebar list's row, 16 for .padding()
  public static let rowPadding = 10.0
  /// from the panel's edge to its settings, in points: not a Form's 10.
  /// the panel reaches this far past the pane's margins, as a focused
  /// header's fill does, so that its settings, the titles and the headers'
  /// switches share one left edge, and the sliders, menus and chevrons one
  /// right edge
  public static let padding = ModuleHeader.trailingOverhang
  /// what a setting is at least, in points: a small menu's height, so that
  /// a checkbox's or a disclosure's row is as tall
  public static let minContentHeight = 20.0
  /// from a title to its panel, in points
  public static let titleGap = 4.0
  /// from a pane's sides to its panels' settings, in points
  public static let margin = 16.0
  /// from a panel to the next, and above the first, in points
  public static let gap = 8.0
  /// a Divider's
  public static let separatorWidth = 1.0

  /// the panel's fill, the system's own colors. not a Form's fill in the
  /// light appearance: darker than the inspector, it read as sunken and
  /// looked like a focused header's gray
  public static func fill(dark: Bool) -> NSColor { dark ? .tertiarySystemFill : .controlBackgroundColor }

  /// where a row is in its panel, for the corners and the separator above
  public struct Position: Equatable, Sendable {
    public var first: Bool
    public var last: Bool
    public init(index: Int, of count: Int) {
      first = index == 0
      last = index == count - 1
    }
    public var topRadius: Double { first ? PanelStyle.radius : 0 }
    public var bottomRadius: Double { last ? PanelStyle.radius : 0 }
  }
}
