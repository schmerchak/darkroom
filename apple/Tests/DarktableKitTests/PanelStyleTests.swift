import AppKit
import Testing
@testable import DarktableKit

struct PanelStyleTests {
  // the first row has the top corners, the last the bottom ones, a row
  // alone all four
  @Test func onlyTheEndsAreRounded() {
    let rows = (0..<3).map { PanelStyle.Position(index: $0, of: 3) }
    #expect(rows.map(\.topRadius) == [PanelStyle.radius, 0, 0])
    #expect(rows.map(\.bottomRadius) == [0, 0, PanelStyle.radius])
    let alone = PanelStyle.Position(index: 0, of: 1)
    #expect(alone.first && alone.last)
  }

  // shorter than a sidebar list's least row, a row leaves a gap in the
  // panel
  @Test func rowsAreAsTallAsTheListsLeast() {
    #expect(PanelStyle.minContentHeight + 2 * PanelStyle.rowPadding >= 32)
  }

  /// the panel over the inspector's own gray
  private func panel(dark: Bool) -> Contrast.RGB {
    var c = NSColor.clear
    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
      c = PanelStyle.fill(dark: dark).usingColorSpace(.sRGB)!
    }
    return Contrast.over(Contrast.RGB(c.redComponent, c.greenComponent, c.blueComponent), alpha: c.alphaComponent,
                         around(dark: dark))
  }
  private func around(dark: Bool) -> Contrast.RGB { Contrast.RGB(hex: dark ? "#262626" : "#f2f2f2")! }

  // the readable colors reach their ratios over these backgrounds, the
  // harder side of each panel (NSColor.contrastBackgrounds): a panel's
  // fill must not be past them. it is lighter than what is around it
  @Test func theFillKeepsTextReadable() {
    #expect(panel(dark: true).r <= 0.25 && panel(dark: true).r > around(dark: true).r)
    #expect(panel(dark: false).r >= 0.9 && panel(dark: false).r > around(dark: false).r)
  }

  // a focused header stands apart from the panel under it, and its text
  // stays over the readable colors' backgrounds
  @Test func aFocusedHeaderIsNotThePanel() {
    let header = Contrast.over(Contrast.RGB(white: 1), alpha: ModuleHeader.focusedAlpha(dark: true), around(dark: true))
    #expect(header.r > panel(dark: true).r + 0.02)
    #expect(header.r <= 0.25)
  }
}
