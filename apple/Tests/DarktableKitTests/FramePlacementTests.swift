import CoreGraphics
import Foundation
import Testing
@testable import DarktableKit

/// a frame's brightness at points of the image, through its placement
private struct Placed {
  let width, height: Int
  let level: [Float]
  let region: FrameRegion

  init(_ frame: Frame) {
    width = frame.width
    height = frame.height
    region = frame.region
    let px = frame.pixels
    level = (0..<(frame.width * frame.height)).map { (px[$0 * 4] + px[$0 * 4 + 1] + px[$0 * 4 + 2]) / 3 }
  }

  /// bilinear, at an image point: the frame's pixel (i, j) is a square
  /// 1 / scale wide from (left + i / scale, top + j / scale), its value at
  /// the square's center
  func at(_ x: Double, _ y: Double) -> Double {
    let tx = (x - region.left) * region.scale - 0.5, ty = (y - region.top) * region.scale - 0.5
    let x0 = Int(tx.rounded(.down)), y0 = Int(ty.rounded(.down))
    let fx = tx - Double(x0), fy = ty - Double(y0)
    func v(_ i: Int, _ j: Int) -> Double {
      Double(level[min(max(j, 0), height - 1) * width + min(max(i, 0), width - 1)])
    }
    return (v(x0, y0) * (1 - fx) + v(x0 + 1, y0) * fx) * (1 - fy)
      + (v(x0, y0 + 1) * (1 - fx) + v(x0 + 1, y0 + 1) * fx) * fy
  }

  /// the mean over a square `box` wide around an image point, so that a
  /// sharp frame and a draft are compared at the draft's detail
  func smooth(_ x: Double, _ y: Double, box: Double) -> Double {
    var sum = 0.0
    for j in 0..<4 {
      for i in 0..<4 {
        sum += at(x + (Double(i) - 1.5) / 4 * box, y + (Double(j) - 1.5) / 4 * box)
      }
    }
    return sum / 16
  }
}

/// how far the picture in `a` lies from the same picture in `b`, in image
/// pixels, over `area`: least squares on b's gradients, with both sampled
/// every `step` image pixels and smoothed over two steps
private func misalignment(_ a: Frame, _ b: Frame, over area: CGRect, step: Double) -> CGVector {
  let a = Placed(a), b = Placed(b)
  let nx = Int(area.width / step), ny = Int(area.height / step)
  func grid(_ f: (Double, Double) -> Double) -> [Double] {
    var out = [Double](repeating: 0, count: nx * ny)
    for j in 0..<ny {
      for i in 0..<nx { out[j * nx + i] = f(area.minX + Double(i) * step, area.minY + Double(j) * step) }
    }
    return out
  }
  let sa = grid { a.smooth($0, $1, box: 2 * step) }
  // a(u) = b(u - s): s is where a has b's picture moved to
  var s = CGVector.zero
  for _ in 0..<8 {
    let sb = grid { b.smooth($0 - s.dx, $1 - s.dy, box: 2 * step) }
    var gxx = 0.0, gxy = 0.0, gyy = 0.0, rx = 0.0, ry = 0.0
    for j in 1..<(ny - 1) {
      for i in 1..<(nx - 1) {
        let k = j * nx + i
        let gx = (sb[k + 1] - sb[k - 1]) / (2 * step), gy = (sb[k + nx] - sb[k - nx]) / (2 * step)
        let r = sa[k] - sb[k]
        gxx += gx * gx; gxy += gx * gy; gyy += gy * gy
        rx -= gx * r; ry -= gy * r
      }
    }
    let det = gxx * gyy - gxy * gxy
    guard det > 0 else { break }
    let dx = (gyy * rx - gxy * ry) / det, dy = (gxx * ry - gxy * rx) / det
    s.dx += dx
    s.dy += dy
    if abs(dx) < 1e-3 && abs(dy) < 1e-3 { break }
  }
  return s
}

/// the middle half of what both frames show, in image pixels
private func shared(_ a: Frame, _ b: Frame) -> CGRect {
  let r = a.region.imageRect.intersection(b.region.imageRect)
  return r.insetBy(dx: r.width / 4, dy: r.height / 4)
}

@Suite(.serialized) @MainActor
struct FramePlacementTests {
  /// a scaled pixel is darktable's sample at the center of the full
  /// resolution pixel its corner lands on (dt_interpolation_resample), so a
  /// frame drawn from its corner at x / scale sat half a frame pixel less
  /// half an image pixel too far right and down
  @Test func aFittedFrameStartsHalfAPixelBeforeTheImage() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 900, height: 600)
    let fit = try #require(session.render())
    #expect(fit.region.x == 0 && fit.region.y == 0)
    #expect(abs(fit.region.left - (0.5 - 0.5 / fit.region.scale)) < 1e-6)
    #expect(abs(fit.region.top - (0.5 - 0.5 / fit.region.scale)) < 1e-6)
    #expect(abs(fit.region.imageRect.minX - fit.region.left) < 1e-9)
  }

  /// the draft and the full-resolution frame that replaces it show the
  /// picture in the same place, within a quarter of a canvas pixel: at fit,
  /// and at 100% where the draft is the first pass at the new scale, as
  /// after a zoom. turned images too, where flip mirrors a scaled image
  /// about another axis than the full one
  @Test(arguments: [0, 6, 3])
  func aDraftLiesWhereTheFullFrameDoes(orientation: Int) throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 900, height: 600)
    if orientation != 0 { session.set(op: "flip", field: "orientation", value: Double(orientation)) }
    let fit = try #require(session.render())
    session.setDraft(0.25)
    let fitDraft = try #require(session.render())
    let atFit = misalignment(fitDraft, fit, over: shared(fitDraft, fit), step: 1 / fitDraft.region.scale)
    // in canvas pixels
    #expect(abs(atFit.dx * fit.region.scale) < 0.25 && abs(atFit.dy * fit.region.scale) < 0.25,
            "orientation \(orientation) at fit: \(atFit) image px at scale \(fit.region.scale)")

    session.setZoom(.region(scale: 1, x: 0.3, y: 0.6))
    let draft = try #require(session.render())
    session.setDraft(1)
    let full = try #require(session.render())
    #expect(abs(full.region.scale - 1) < 1e-6 && abs(draft.region.scale - 0.25) < 1e-6)
    let at100 = misalignment(draft, full, over: shared(draft, full), step: 1 / draft.region.scale)
    #expect(abs(at100.dx) < 0.25 && abs(at100.dy) < 0.25, "orientation \(orientation) at 100%: \(at100) px")
  }
}
