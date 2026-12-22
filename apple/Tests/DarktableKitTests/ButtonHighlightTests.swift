import Testing
@testable import DarktableKit

struct ButtonHighlightTests {
  @Test func phaseFollowsPointerAndPress() {
    #expect(ButtonHighlight.phase(hovered: false, pressed: false) == .rest)
    #expect(ButtonHighlight.phase(hovered: true, pressed: false) == .hovered)
    #expect(ButtonHighlight.phase(hovered: true, pressed: true) == .pressed)
    // the pointer dragged off a pressed button
    #expect(ButtonHighlight.phase(hovered: false, pressed: true) == .pressed)
    // a disabled button shows nothing
    #expect(ButtonHighlight.phase(hovered: true, pressed: false, enabled: false) == .rest)
  }

  @Test func fillGrowsWithThePhase() {
    #expect(ButtonHighlight.fillAlpha(.rest) == 0)
    #expect(ButtonHighlight.fillAlpha(.hovered) > 0)
    #expect(ButtonHighlight.fillAlpha(.pressed) > ButtonHighlight.fillAlpha(.hovered))
  }

  // the fills come out as AppKit's accessory bar bezel did on the
  // inspector's panels, within one 8-bit code
  @Test func fillMatchesTheSystemBezel() {
    let light = Contrast.RGB(white: 242 / 255), dark = Contrast.RGB(white: 38 / 255)
    func byte(_ c: Contrast.RGB) -> Double { c.r * 255 }
    #expect(abs(byte(Contrast.over(.init(white: 0), alpha: ButtonHighlight.fillAlpha(.hovered), light)) - 224) <= 1)
    #expect(abs(byte(Contrast.over(.init(white: 0), alpha: ButtonHighlight.fillAlpha(.pressed), light)) - 202) <= 1)
    #expect(abs(byte(Contrast.over(.init(white: 1), alpha: ButtonHighlight.fillAlpha(.hovered), dark)) - 54) <= 1)
    #expect(abs(byte(Contrast.over(.init(white: 1), alpha: ButtonHighlight.fillAlpha(.pressed), dark)) - 74) <= 1)
  }

  // on its fill the icon stays at 4.5:1 or more over the worst-case panels
  // the app's readable colors are fitted to (#e6e6e6, #404040), in the
  // label color (0.85 of black or white); the secondary color would not
  @Test func iconOnTheFillReadsAtTextContrast() {
    for (ink, panel) in [(Contrast.RGB(white: 0), Contrast.RGB(white: 0.9)),
                         (Contrast.RGB(white: 1), Contrast.RGB(white: 0.25))] {
      let secondary = Contrast.alpha(reaching: Contrast.Target.text.rawValue, color: ink, over: panel)!
      for phase in [ButtonHighlight.Phase.hovered, .pressed] {
        let fill = Contrast.over(ink, alpha: ButtonHighlight.fillAlpha(phase), panel)
        #expect(ButtonHighlight.iconIsPrimary(phase))
        #expect(Contrast.ratio(Contrast.over(ink, alpha: 0.85, fill), fill) >= 4.5)
        if phase == .pressed { #expect(Contrast.ratio(Contrast.over(ink, alpha: secondary, fill), fill) < 4.5) }
      }
    }
    #expect(!ButtonHighlight.iconIsPrimary(.rest))
  }
}
