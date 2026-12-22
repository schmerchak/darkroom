import Foundation
import Testing
@testable import DarktableKit

/// a Sony raw from darktable's integration tests, made to test highlight
/// recovery: its sky is blown on the sensor
private var blownRaw: String {
  let copy = Fixture.scratch.appending(path: "hlrecovery-\(UUID().uuidString).arw")
  try! FileManager.default.copyItem(
    at: Fixture.repo.appending(path: "src/tests/integration/images/hlrecovery.arw"), to: copy)
  return copy.path
}

/// the share of pixels where two masks of the same size differ, with b
/// read through `at` (a's point to b's), every few pixels
private func mismatch(_ a: RawClippingMask, _ b: RawClippingMask,
                      at: (Int, Int) -> (Int, Int)?) -> Double {
  var differ = 0, n = 0
  for y in stride(from: 0, to: a.height, by: 3) {
    for x in stride(from: 0, to: a.width, by: 3) {
      guard let (bx, by) = at(x, y), bx >= 0, by >= 0, bx < b.width, by < b.height else { continue }
      n += 1
      if a[x, y] != b[bx, by] { differ += 1 }
    }
  }
  return n > 0 ? Double(differ) / Double(n) : 1
}

private func clipped(_ m: RawClippingMask) -> Double {
  Double(m.pixels.reduce(0) { $0 + ($1 != 0 ? 1 : 0) }) / Double(m.pixels.count)
}

@Suite(.serialized) @MainActor
struct RawClippingTests {
  @Test func coversTheImageWithTheFramesGeometry() throws {
    let s = try #require(Fixture.engine.open(path: blownRaw))
    #expect(s.rawClipping() == nil, "no pass has built the pipe yet")
    #expect(s.geometry == 0)
    s.setViewport(width: 900, height: 600)
    let frame = try #require(s.render())
    let mask = try #require(s.rawClipping())
    #expect(mask.width == frame.region.imageWidth && mask.height == frame.region.imageHeight)
    #expect(mask.geometry == frame.geometry && mask.geometry == s.geometry && mask.geometry != 0)
    let share = clipped(mask)
    #expect(share > 0.01 && share < 0.9, "share clipped \(share)")
  }

  // a mask made from the full pipe lines up with drafts of the same edit
  @Test func draftsShareTheGeometry() throws {
    let s = try #require(Fixture.engine.open(path: blownRaw))
    s.setViewport(width: 900, height: 600)
    let full = try #require(s.render())
    s.setDraft(0.25)
    s.set(op: "exposure", field: "exposure", value: 1)
    let draft = try #require(s.render())
    #expect(draft.width < full.width)
    #expect(draft.geometry == full.geometry)
  }

  // the threshold is rawprepare's white point as edited
  @Test func followsTheWhitePoint() throws {
    let s = try #require(Fixture.engine.open(path: blownRaw))
    s.setViewport(width: 900, height: 600)
    _ = try #require(s.render())
    let before = clipped(try #require(s.rawClipping()))
    let white = try #require(s.get(op: "rawprepare", field: "raw_white_point"))
    s.set(op: "rawprepare", field: "raw_white_point", value: white / 4)
    _ = try #require(s.render())
    let after = clipped(try #require(s.rawClipping()))
    #expect(after > before * 1.5, "\(before) -> \(after)")
  }

  @Test func turnsWithTheImage() throws {
    let s = try #require(Fixture.engine.open(path: blownRaw))
    s.setViewport(width: 900, height: 600)
    let upright = try #require(s.render())
    let a = try #require(s.rawClipping())
    s.set(op: "flip", field: "orientation", value: 3)  // 180°
    let turned = try #require(s.render())
    #expect(turned.geometry != upright.geometry)
    let b = try #require(s.rawClipping())
    #expect(b.geometry == turned.geometry)
    #expect(b.width == a.width && b.height == a.height)
    let m = mismatch(a, b) { (a.width - 1 - $0, a.height - 1 - $1) }
    #expect(m < 0.002, "mismatch \(m)")
    // and not the same mask unturned: the sky is at the top
    #expect(mismatch(a, b) { ($0, $1) } > 0.05)
  }

  @Test func cropsWithTheImage() throws {
    let s = try #require(Fixture.engine.open(path: blownRaw))
    s.setViewport(width: 900, height: 600)
    _ = try #require(s.render())
    let a = try #require(s.rawClipping())
    s.batch {
      s.set(op: "crop", field: "cx", value: 0.2)
      s.set(op: "crop", field: "cy", value: 0.1)
      s.set(op: "crop", field: "cw", value: 0.7)
      s.set(op: "crop", field: "ch", value: 0.6)
    }
    let cropped = try #require(s.render())
    let b = try #require(s.rawClipping())
    #expect(b.width == cropped.region.imageWidth && b.height == cropped.region.imageHeight)
    #expect(abs(Double(b.width) - 0.5 * Double(a.width)) < 4)
    #expect(abs(Double(b.height) - 0.5 * Double(a.height)) < 4)
    // b's (0, 0) is a's crop corner, give or take the crop's rounding
    let x0 = Int((0.2 * Double(a.width)).rounded()), y0 = Int((0.1 * Double(a.height)).rounded())
    let best = (-2...2).flatMap { dx in (-2...2).map { dy in (dx, dy) } }.map { d in
      mismatch(b, a) { ($0 + x0 + d.0, $1 + y0 + d.1) }
    }.min()!
    #expect(best < 0.002, "mismatch \(best)")
    #expect(clipped(b) > 0.001)
  }
}
