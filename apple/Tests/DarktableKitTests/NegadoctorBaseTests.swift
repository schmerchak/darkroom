import Foundation
import Testing
@testable import DarktableKit

/// a camera scan of a black-and-white negative, made up, row by row: a
/// picture whose thinnest shadows are `shadows` over a base + fog of 0.3,
/// with 1% grain, under a warm light. a rebate (unexposed film, at the
/// base's density) can run along any side, with clipped sprocket holes in
/// it, and a scanner's mask (no light) outside it
private struct ScanBuilder {
  static let baseDensity = 0.3
  static let warm = [1.0, 0.9, 0.74]
  var width = 300, height = 200
  /// the picture's thinnest density over the base
  var shadows = 0.08
  /// a band of flat, thin picture along the bottom (a dark foreground,
  /// a night sky), this many rows
  var flatShadowRows = 0
  var rebate: (top: Int, bottom: Int, left: Int, right: Int) = (0, 0, 0, 0)
  var holes = false
  /// rows of the scanner's mask above everything
  var mask = 0

  var base: [Double] { Self.warm.map { $0 * pow(10, -Self.baseDensity) } }

  func make() -> PixelBuffer {
    var rng = SplitMix(seed: 21)
    var pixels = [Float]()
    pixels.reserveCapacity(width * height * 4)
    for y in 0..<height {
      for x in 0..<width {
        let u = Double(x) / Double(width - 1), v = Double(y) / Double(height - 1)
        // smooth tones over the frame, from the thinnest shadows to 1.4
        // over the base, with texture
        let tone = 0.5 + 0.25 * sin(u * 9 + v * 4) + 0.2 * cos(v * 13 - u * 3) + 0.05 * sin(u * 61) * cos(v * 47)
        var density = Self.baseDensity + shadows + 1.3 * min(max(tone, 0), 1)
        if y >= height - flatShadowRows { density = Self.baseDensity + shadows }
        var light = false
        let inRebate = y < rebate.top || y >= height - rebate.bottom || x < rebate.left
          || x >= width - rebate.right
        if inRebate {
          density = Self.baseDensity
          // holes in the middle of a top or bottom rebate, 1/3 of its length
          if holes, y < rebate.top || y >= height - rebate.bottom {
            let band = y < rebate.top ? rebate.top : rebate.bottom
            let inBand = y < rebate.top ? y : y - (height - rebate.bottom)
            light = inBand >= band / 4 && inBand < band * 3 / 4 && (x % 24) < 8
          }
        }
        if y < mask {
          pixels += [0.001, 0.001, 0.001, 1]
          continue
        }
        if light {
          pixels += [1, 1, 1, 1]
          continue
        }
        let t = pow(10, -density) * (1 + 0.01 * rng.gaussian())
        pixels += Self.warm.map { Float(t * $0) } + [1]
      }
    }
    return PixelBuffer(width: width, height: height, pixels: pixels)
  }
}

/// deterministic noise, so that the tests do not flake
private struct SplitMix {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }
  mutating func gaussian() -> Double {
    sqrt(-2 * log(max(uniform(), 1e-12))) * cos(2 * .pi * uniform())
  }
}

private func close(_ a: [Double], _ b: [Double], _ tolerance: Double) -> Bool {
  zip(a, b).allSatisfy { abs($0 / $1 - 1) < tolerance }
}

struct NegadoctorBaseTests {
  @Test func aRebateAlongTheTopAndBottomGivesTheBase() throws {
    var scan = ScanBuilder()
    scan.rebate = (14, 14, 0, 0)
    scan.holes = true
    let base = try #require(Negadoctor.filmBase(in: scan.make()))
    #expect(base.source == .rebate)
    #expect(close(base.color, scan.base, 0.01), "\(base.color) vs \(scan.base)")
  }

  @Test func aNarrowRebateOnOneSideIsFound() throws {
    // 1.3% of the frame: fewer pixels than the brightest 2% the whole
    // image's estimate averages
    var scan = ScanBuilder()
    scan.rebate = (0, 0, 4, 0)
    let base = try #require(Negadoctor.filmBase(in: scan.make()))
    #expect(base.source == .rebate)
    #expect(close(base.color, scan.base, 0.01), "\(base.color) vs \(scan.base)")
  }

  @Test func aScannersMaskOutsideTheRebateIsLeftOut() throws {
    var scan = ScanBuilder()
    scan.rebate = (20, 0, 0, 0)
    scan.mask = 6
    let base = try #require(Negadoctor.filmBase(in: scan.make()))
    #expect(base.source == .rebate)
    #expect(close(base.color, scan.base, 0.01), "\(base.color) vs \(scan.base)")
  }

  @Test func withoutARebateTheBaseIsEstimatedAndSaysSo() throws {
    let scan = ScanBuilder()
    let base = try #require(Negadoctor.filmBase(in: scan.make()))
    #expect(base.source == .shadows)
    // clearer than the thinnest shadows, so that they do not print black,
    // and within 0.1 density of the real base, which is 0.08 clearer than
    // they are: reading the brightest 2% as the base, as F14 did, was 0.16
    // off here
    let thinnest = ScanBuilder.warm.map { $0 * pow(10, -(ScanBuilder.baseDensity + scan.shadows)) }
    for c in 0..<3 {
      #expect(base.color[c] > thinnest[c], "\(base.color)")
      #expect(abs(log10(base.color[c] / scan.base[c])) < 0.1, "\(base.color)")
    }
  }

  @Test func textureInTheShadowsAlongAnEdgeIsNotARebate() throws {
    // the picture's own shadows reach the edges everywhere here, thinner
    // at some places than others
    var scan = ScanBuilder()
    scan.shadows = 0.02
    let base = try #require(Negadoctor.filmBase(in: scan.make()))
    #expect(base.source == .shadows)
  }

  @Test func aPickedAreaIsTakenAsTheBase() throws {
    // the user's area: mostly rebate, some holes, a bit of picture
    var scan = ScanBuilder()
    scan.rebate = (14, 14, 0, 0)
    scan.holes = true
    let image = scan.make()
    let area = crop(image, x: 0, y: 0, width: 300, height: 18)
    let base = try #require(Negadoctor.filmBase(inArea: area))
    #expect(base.source == .area)
    #expect(close(base.color, scan.base, 0.01), "\(base.color) vs \(scan.base)")
  }

  @Test func aPickedAreaOfPictureIsTakenAsItIs() throws {
    // the user knows best: a picked area is the base, even where it is not
    let scan = ScanBuilder()
    let area = crop(scan.make(), x: 100, y: 50, width: 40, height: 40)
    let base = try #require(Negadoctor.filmBase(inArea: area))
    #expect(base.source == .area)
    #expect(base.color[0] < scan.base[0])
  }

  @Test func aTinyAreaHasNoBase() {
    let area = crop(ScanBuilder().make(), x: 0, y: 0, width: 2, height: 2)
    #expect(Negadoctor.filmBase(inArea: area) == nil)
  }

  @Test func autoAdjustOnAPictureAreaLeavesTheRebateOut() throws {
    var scan = ScanBuilder()
    scan.rebate = (14, 14, 0, 0)
    scan.holes = true
    let image = scan.make()
    let base = try #require(Negadoctor.filmBase(in: image))
    var values: [String: Double] = ["film_stock": 0, "exposure": 1, "black": 0.0755, "D_max": 2.2,
                                    "offset": -0.05, "gamma": 5]
    values.merge(Negadoctor.sampledFilmBase(base.color)) { $1 }
    let whole = Negadoctor.autoPrint(in: image, base: base.color, values)
    // the picture only: its clearest part, denser than the rebate, is
    // what prints black
    let picture = crop(image, x: 0, y: 20, width: 300, height: 160)
    let inArea = Negadoctor.autoPrint(in: picture, base: base.color, values)
    #expect(abs(try #require(inArea["black"]) - #require(whole["black"])) > 0.005, "\(inArea) \(whole)")
  }
}

func crop(_ b: PixelBuffer, x: Int, y: Int, width: Int, height: Int) -> PixelBuffer {
  var pixels = [Float]()
  for row in y..<(y + height) {
    let start = (row * b.width + x) * 4
    pixels += b.pixels[start..<(start + width * 4)]
  }
  return PixelBuffer(width: width, height: height, pixels: pixels)
}
