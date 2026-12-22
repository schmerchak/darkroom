/// the hover and pressed states of the inspector's icon-only buttons: a
/// rounded fill inside the button's slot, as AppKit's accessory bar bezel
/// shows while the pointer is over a button
public enum ButtonHighlight {
  public enum Phase: Sendable { case rest, hovered, pressed }

  /// pressed wins over hovered: a press can outlast the pointer leaving
  public static func phase(hovered: Bool, pressed: Bool, enabled: Bool = true) -> Phase {
    guard enabled else { return .rest }
    return pressed ? .pressed : hovered ? .hovered : .rest
  }

  /// the fill's opacity, black in the light appearance and white in the
  /// dark: AppKit's accessory bar bezel (NSButton, bezelStyle
  /// .accessoryBar) measured on the inspector's panels, #f2f2f2 -> #e0e0e0
  /// and #262626 -> #363636 at rest, #cacaca and #4a4a4a highlighted
  public static func fillAlpha(_ phase: Phase) -> Double {
    switch phase {
    case .rest: 0
    case .hovered: 0.075
    case .pressed: 0.165
    }
  }

  /// the icon takes the label color on a fill: the secondary color the
  /// icons have at rest drops below 4.5:1 on the light pressed fill
  public static func iconIsPrimary(_ phase: Phase) -> Bool { phase != .rest }

  /// the fill's corner radius, in points, as the bezel's
  public static let cornerRadius = 5.0
}
