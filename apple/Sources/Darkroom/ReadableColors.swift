import AppKit
import DarktableKit
import SwiftUI

// the system's label colors, made just strong enough to read. SwiftUI's
// .secondary in the inspector's list came out at about 43% of black in
// light and 36% of white in dark, 3.0-3.2:1 on the panel: below WCAG's
// 4.5:1 for text. these start from the system colors, which carry Increase
// Contrast's stronger variants, and raise only their opacity, per
// appearance, until they reach the ratio over the panels they sit on
extension NSColor {
  /// captions, setting names and reasons: 4.5:1, text
  static let readableSecondaryLabel = raised(.secondaryLabelColor, to: .text, name: "readableSecondaryLabel")
  /// what is shown grayed out, and lines in graphs: 3:1, as WCAG asks of
  /// what is not text
  static let readableTertiaryLabel = raised(.tertiaryLabelColor, to: .large, name: "readableTertiaryLabel")

  /// the panels' backgrounds the ratio is reached over: a little darker
  /// than the light inspector (#f2f2f2) and a little lighter than the
  /// overlays on the canvas (#3f3f3f) and the dark inspector (#262626), the
  /// harder side of each for text drawn translucent
  static let contrastBackgrounds = (light: Contrast.RGB(white: 0.9), dark: Contrast.RGB(white: 0.25))

  private static func raised(_ base: NSColor, to target: Contrast.Target, name: String) -> NSColor {
    NSColor(name: NSColor.Name(name)) { appearance in
      let dark = appearance.isDark
      // in a vibrant appearance, as a view drawing itself in the inspector
      // has, label colors are opaque grays for the system to blend with
      // what is behind: drawn as they are, the curve's grid was 1.6:1
      let vibrant = appearance.bestMatch(from: [.vibrantLight, .vibrantDark]) != nil
      let source = vibrant ? NSAppearance(named: dark ? .darkAqua : .aqua) ?? appearance : appearance
      var resolved = base
      source.performAsCurrentDrawingAppearance {
        resolved = base.usingColorSpace(.sRGB) ?? base
      }
      let rgb = Contrast.RGB(Double(resolved.redComponent), Double(resolved.greenComponent), Double(resolved.blueComponent))
      guard let alpha = Contrast.alpha(reaching: target.rawValue, color: rgb, alpha: Double(resolved.alphaComponent),
                                       over: dark ? contrastBackgrounds.dark : contrastBackgrounds.light)
      else { return resolved.withAlphaComponent(1) }
      return resolved.withAlphaComponent(CGFloat(alpha))
    }
  }
}

extension NSAppearance {
  /// the vibrant ones too, as a view drawing itself in the inspector has
  var isDark: Bool { [.darkAqua, .vibrantDark].contains(bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark])) }
}

extension ShapeStyle where Self == Color {
  /// see NSColor.readableSecondaryLabel
  static var readableSecondary: Color { Color(nsColor: .readableSecondaryLabel) }
  /// see NSColor.readableTertiaryLabel
  static var readableTertiary: Color { Color(nsColor: .readableTertiaryLabel) }
}

/// a setting's name, then its control at the trailing edge, as the list
/// lays out a picker or LabeledContent, with the name in the label color
/// the list gives it while the window is active, or grayed out at 3:1
/// when disabled. the list's own style faded names to 3:1 while the
/// window was inactive, and left them at full strength when disabled.
/// not for toggles, which the list lays out the same way: theirs would
/// move the checkbox to the trailing edge
struct ReadableLabeledContentStyle: LabeledContentStyle {
  func makeBody(configuration: Configuration) -> some View {
    Row(configuration: configuration)
  }

  private struct Row: View {
    let configuration: Configuration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
      HStack(alignment: .firstTextBaseline) {
        configuration.label
          .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.readableTertiary))
        Spacer(minLength: 8)
        configuration.content
      }
    }
  }
}

extension View {
  /// see ReadableLabeledContentStyle
  func readableLabel() -> some View { labeledContentStyle(ReadableLabeledContentStyle()) }
}
