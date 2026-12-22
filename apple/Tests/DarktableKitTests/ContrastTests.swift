import Testing
@testable import DarktableKit

struct ContrastTests {
  private func hex(_ s: String) -> Contrast.RGB { Contrast.RGB(hex: s)! }

  @Test func luminanceRunsFromBlackToWhite() {
    #expect(Contrast.luminance(hex("000000")) == 0)
    #expect(abs(Contrast.luminance(hex("ffffff")) - 1) < 1e-12)
    // the coefficients: green weighs most, blue least
    #expect(abs(Contrast.luminance(hex("ff0000")) - 0.2126) < 1e-9)
    #expect(abs(Contrast.luminance(hex("00ff00")) - 0.7152) < 1e-9)
    #expect(abs(Contrast.luminance(hex("0000ff")) - 0.0722) < 1e-9)
    // middle gray 0x80 is about 21.6% of white's light, not half
    #expect(abs(Contrast.luminance(hex("808080")) - 0.2159) < 1e-4)
  }

  // pairs whose ratios WebAIM's checker and the WCAG understanding
  // documents give
  @Test func knownPairs() {
    #expect(abs(Contrast.ratio(hex("000000"), hex("ffffff")) - 21) < 1e-9)
    #expect(Contrast.ratio(hex("777777"), hex("777777")) == 1)
    // the classic edge: #767676 is the lightest gray that passes AA on white
    #expect(abs(Contrast.ratio(hex("767676"), hex("ffffff")) - 4.54) < 0.01)
    #expect(abs(Contrast.ratio(hex("777777"), hex("ffffff")) - 4.48) < 0.01)
    #expect(abs(Contrast.ratio(hex("0000ff"), hex("ffffff")) - 8.59) < 0.01)
    #expect(abs(Contrast.ratio(hex("ff0000"), hex("ffffff")) - 4.0) < 0.01)
    #expect(abs(Contrast.ratio(hex("959595"), hex("ffffff")) - 3.0) < 0.01)
    // order does not matter
    #expect(Contrast.ratio(hex("ffffff"), hex("0000ff")) == Contrast.ratio(hex("0000ff"), hex("ffffff")))
  }

  @Test func targets() {
    #expect(Contrast.ratio(hex("767676"), hex("ffffff")) >= Contrast.Target.text.rawValue)
    #expect(Contrast.ratio(hex("777777"), hex("ffffff")) < Contrast.Target.text.rawValue)
    #expect(Contrast.Target.large.rawValue == 3)
  }

  @Test func blendingIsInSRGBValues() {
    // white at half over black is 0x80, not linear light's 0xbc
    #expect(Contrast.over(hex("ffffff"), alpha: 0.5, hex("000000")).description == "#808080")
    #expect(Contrast.over(hex("ffffff"), alpha: 1, hex("123456")) == hex("ffffff"))
    #expect(Contrast.over(hex("ffffff"), alpha: 0, hex("123456")) == hex("123456"))
  }

  @Test func hexRoundTrips() {
    #expect(hex("#1a2b3c").description == "#1a2b3c")
    #expect(Contrast.RGB(hex: "12345") == nil)
    #expect(Contrast.RGB(hex: "zzzzzz") == nil)
  }

  @Test func sampleFindsTheTextOnItsBackground() {
    let bg = hex("2a2a2a"), text = hex("e6e6e6")
    // a mostly background region, a glyph's solid core, its antialiased
    // edge, and one stray white pixel that is not text
    var pixels = Array(repeating: bg, count: 300)
    pixels += Array(repeating: text, count: 20)
    pixels += Array(repeating: Contrast.over(text, alpha: 0.5, bg), count: 30)
    pixels.append(hex("ffffff"))
    let s = Contrast.sample(pixels)!
    #expect(s.background == bg)
    #expect(s.foreground == text)
    #expect(abs(s.ratio - Contrast.ratio(text, bg)) < 1e-12)
  }

  @Test func sampleOfAPlainRegionIsOneToOne() {
    let s = Contrast.sample(Array(repeating: hex("808080"), count: 50))!
    #expect(s.ratio == 1)
    #expect(Contrast.sample([]) == nil)
  }
}

struct ContrastAlphaTests {
  private func hex(_ s: String) -> Contrast.RGB { Contrast.RGB(hex: s)! }

  @Test func leastAlphaReachingATarget() {
    let black = hex("000000"), white = hex("ffffff")
    // black over white reaches 4.5:1 at 0x76 or darker, about 54% black
    let a = Contrast.alpha(reaching: 4.5, color: black, over: white)!
    #expect(abs(a - 0.5375) < 0.005)
    #expect(Contrast.ratio(Contrast.over(black, alpha: a, white), white) >= 4.5)
    #expect(Contrast.ratio(Contrast.over(black, alpha: a - 0.01, white), white) < 4.5)
    // white on a dark gray
    let b = Contrast.alpha(reaching: 3, color: white, over: hex("262626"))!
    #expect(abs(Contrast.ratio(Contrast.over(white, alpha: b, hex("262626")), hex("262626")) - 3) < 0.001)
  }

  @Test func neverLessThanTheColorsOwnAlpha() {
    #expect(Contrast.alpha(reaching: 1.5, color: hex("000000"), alpha: 0.85, over: hex("ffffff")) == 0.85)
  }

  @Test func unreachableIsNil() {
    // mid gray cannot reach 4.5:1 on white or on black
    #expect(Contrast.alpha(reaching: 4.5, color: hex("aaaaaa"), over: hex("ffffff")) == nil)
    #expect(Contrast.alpha(reaching: 21.5, color: hex("000000"), over: hex("ffffff")) == nil)
  }
}
