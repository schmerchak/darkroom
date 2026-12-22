import CoreGraphics
import Foundation
import Metal
import Testing
@testable import DarktableKit

private func close(_ a: CGPoint, _ b: CGPoint, _ tolerance: Double = 1e-9) -> Bool {
  abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
}

// points of the unit square that tell all eight orientations apart
private let probes = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0.25, y: 0.125), CGPoint(x: 0.6, y: 0.9)]

struct OrientationTests {
  @Test func fourRotationsReturnToTheStart() {
    for o in Orientation.all {
      var left = o, right = o
      for _ in 0..<4 {
        left = left.applying(.rotateLeft)
        right = right.applying(.rotateRight)
      }
      #expect(left == o)
      #expect(right == o)
      #expect(o.applying(.rotateLeft).applying(.rotateRight) == o)
      #expect(o.applying(.rotateLeft) != o)
    }
  }

  @Test func aFlipTwiceReturnsToTheStart() {
    for o in Orientation.all {
      #expect(o.applying(.flipHorizontal).applying(.flipHorizontal) == o)
      #expect(o.applying(.flipVertical).applying(.flipVertical) == o)
      #expect(o.applying(.flipHorizontal) != o)
    }
  }

  // darktable's own values (common/image.h:148-154) from flip.c's buttons
  @Test func turnsAnUprightImageAsDarktableDoes() {
    #expect(Orientation.none.applying(.rotateRight).rawValue == 5)  // ORIENTATION_ROTATE_CW_90_DEG
    #expect(Orientation.none.applying(.rotateLeft).rawValue == 6)  // ORIENTATION_ROTATE_CCW_90_DEG
    #expect(Orientation.none.applying(.flipHorizontal).rawValue == 2)
    #expect(Orientation.none.applying(.flipVertical).rawValue == 1)
    #expect(Orientation.clockwise.applying(.rotateRight) == .halfTurn)
    // _flip_h on a swapped image flips the other bit: transpose
    #expect(Orientation.clockwise.applying(.flipHorizontal).rawValue == 4)
  }

  // each button turns what is shown, whatever the image was turned to
  // before: the new orientation's pixel mapping (flip.c distort_transform)
  // is the old one followed by the turn
  @Test func aTurnComposesWithTheOrientation() {
    for o in Orientation.all {
      for turn in Orientation.Turn.allCases {
        let after = o.applying(turn)
        for p in probes {
          #expect(close(after.map(p), turn.orientation.map(o.map(p))), "\(o) \(turn) \(p)")
        }
      }
    }
  }

  @Test func rightTurnsClockwise() {
    // the top left corner goes to the top right
    #expect(Orientation.Turn.rotateRight.orientation.map(.zero) == CGPoint(x: 1, y: 0))
    #expect(Orientation.Turn.rotateLeft.orientation.map(.zero) == CGPoint(x: 0, y: 1))
    #expect(Orientation.Turn.flipHorizontal.orientation.map(.zero) == CGPoint(x: 1, y: 0))
    #expect(Orientation.Turn.flipVertical.orientation.map(.zero) == CGPoint(x: 0, y: 1))
  }

  @Test func unmapUndoesMap() {
    for o in Orientation.all {
      for p in probes { #expect(close(o.unmap(o.map(p)), p)) }
    }
  }

  @Test func relativeTakesOneOrientationToAnother() {
    for a in Orientation.all {
      for b in Orientation.all {
        let r = b.relative(to: a)
        for p in probes { #expect(close(r.map(a.map(p)), b.map(p))) }
      }
      #expect(a.relative(to: a) == .none)
    }
  }

  @Test func autodetectIsTheCamerasOrientation() {
    #expect(Orientation.effective(stored: -1, enabled: true, image: .clockwise) == .clockwise)
    #expect(Orientation.effective(stored: 3, enabled: true, image: .clockwise) == .halfTurn)
    // switched off, the module turns nothing (flip.c commit_params never runs)
    #expect(Orientation.effective(stored: 3, enabled: false, image: .clockwise) == .none)
  }

  // crop.c _crop_handle_flip moves the crop with the image: its edges are
  // the cropped rectangle mapped by the turn
  @Test func theCropTurnsWithTheImage() {
    let crop = CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.3)
    for turn in Orientation.Turn.allCases {
      let e = Orientation.cropEdges((crop.minX, crop.minY, crop.maxX, crop.maxY), after: turn)
      let expected = turn.orientation.map(crop)
      #expect(abs(e.left - expected.minX) < 1e-12 && abs(e.top - expected.minY) < 1e-12, "\(turn)")
      #expect(abs(e.right - expected.maxX) < 1e-12 && abs(e.bottom - expected.maxY) < 1e-12, "\(turn)")
    }
  }
}

struct CanvasTurnTests {
  private let canvas = CGSize(width: 1800, height: 1200)
  private let image = CGSize(width: 6000, height: 4000)

  @Test func aFittedViewFitsTheTurnedImage() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.turn(by: .counterclockwise)
    #expect(z.fitting)
    #expect(z.image == CGSize(width: 4000, height: 6000))
    #expect(abs(z.scale - 0.2) < 1e-12)
    #expect(z.request == .fit)
  }

  // as Preview: the zoom stays, and the part of the picture shown turns
  @Test func aZoomedViewKeepsItsScaleAndShowsTheSamePart() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoom(to: 1, about: CGPoint(x: 1500, y: 300))
    let centerFraction = CGPoint(x: z.center.x / 6000, y: z.center.y / 4000)
    z.turn(by: .clockwise)
    #expect(z.scale == 1)
    #expect(!z.fitting)
    let turned = Orientation.clockwise.map(centerFraction)
    #expect(close(CGPoint(x: z.center.x / 4000, y: z.center.y / 6000), turned, 1e-9))
  }

  @Test func fourTurnsReturnTheView() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoom(to: 0.5, about: CGPoint(x: 400, y: 900))
    let start = z
    for _ in 0..<4 { z.turn(by: .counterclockwise) }
    #expect(z.image == start.image)
    #expect(close(z.center, start.center, 1e-6))
    #expect(z.scale == start.scale)
  }

  @Test func aFlipKeepsTheSize() {
    var z = CanvasZoom(canvas: canvas, image: image)
    z.zoom(to: 1, about: CGPoint(x: 300, y: 300))
    let c = z.center
    z.turn(by: .mirrored)
    #expect(z.image == image)
    #expect(abs(z.center.x - (6000 - c.x)) < 1e-6 && abs(z.center.y - c.y) < 1e-6)
  }
}

/// mean level of a rectangle given in fractions of the frame
private func meanLevel(_ frame: Frame, fraction r: CGRect) -> Double {
  let w = Double(frame.width), h = Double(frame.height)
  return meanLevel(frame, CGRect(x: r.minX * w, y: r.minY * h, width: r.width * w, height: r.height * h))
}

@Suite(.serialized) @MainActor
struct EngineOrientationTests {
  private func shown(_ s: EditSession) -> Orientation {
    Orientation.effective(stored: s.get(op: "flip", field: "orientation") ?? -1,
                          enabled: s.isEnabled(op: "flip") ?? false, image: s.imageOrientation)
  }

  private func turn(_ s: EditSession, _ t: Orientation.Turn) {
    s.set(op: "flip", field: "orientation", value: Double(shown(s).applying(t).rawValue))
  }

  @Test func aFrameSaysHowItWasTurned() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 900, height: 600)
    let upright = try #require(s.render())
    #expect(upright.orientation == shown(s))
    s.set(op: "flip", field: "orientation", value: Double(Orientation.clockwise.rawValue))
    let turned = try #require(s.render())
    #expect(turned.orientation == .clockwise)
    #expect(turned.region.imageWidth == upright.region.imageHeight)
    #expect(turned.region.imageHeight == upright.region.imageWidth)
    #expect(s.setEnabled(op: "flip", false))
    let off = try #require(s.render())
    #expect(off.orientation == .none)
  }

  @Test func fourRotationsGiveTheSameFrame() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 900, height: 600)
    let start = try #require(s.render())
    for _ in 0..<4 {
      turn(s, .rotateLeft)
      _ = try #require(s.render())
    }
    let end = try #require(s.render())
    #expect(end.orientation == start.orientation)
    #expect(end.width == start.width && end.height == start.height)
    var worst: Float = 0
    for i in 0..<min(start.pixels.count, end.pixels.count) { worst = max(worst, abs(start.pixels[i] - end.pixels[i])) }
    #expect(worst < 1e-4, "largest difference \(worst)")
  }

  // the turned render shows each part of the picture where the turn puts it
  @Test func aRotationMatchesTheFrameTurned() throws {
    for t in Orientation.Turn.allCases {
      let s = try #require(Fixture.engine.open(path: Fixture.raw))
      // square, so that both fit at the same scale
      s.setViewport(width: 600, height: 600)
      let before = try #require(s.render())
      turn(s, t)
      let after = try #require(s.render())
      #expect(after.orientation == shown(s))
      // a block's edge can land a pixel apart, as the turned image is
      // scaled to whole pixels: on the chart's sharp edges that moves a
      // block's mean by a few percent
      var differ = 0.0, total = 0.0, spread = 0.0
      for by in 0..<8 {
        for bx in 0..<8 {
          let block = CGRect(x: Double(bx) / 8, y: Double(by) / 8, width: 1 / 8, height: 1 / 8)
          let a = meanLevel(before, fraction: block)
          let b = meanLevel(after, fraction: t.orientation.map(block))
          let elsewhere = meanLevel(after, fraction: block)
          differ = max(differ, abs(a - b) / max(a, 0.01))
          total += abs(a - b)
          spread += abs(a - elsewhere)
        }
      }
      #expect(differ < 0.1, "\(t): blocks differ by up to \(differ)")
      // the comparison can tell places apart: blocks in the wrong place
      // differ many times more
      #expect(spread > 10 * total, "\(t): \(total) vs \(spread)")
    }
  }
}

/// the canvas draws a frame rendered before a turn through the vframe
/// shader: each pixel lands where Orientation.map puts it
struct TurnedFrameShaderTests {
  @Test func eachPixelLandsWhereTheTurnPutsIt() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let w = 4, h = 2
    let pixels = (0..<(w * h)).map { SIMD4<Float>(Float($0), 0, 0, 1) }
    let src = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
    src.storageMode = .shared
    let input = try #require(device.makeTexture(descriptor: src))
    input.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: pixels, bytesPerRow: w * 16)
    let lib = try device.makeLibrary(source: CanvasShader.source, options: nil)
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = lib.makeFunction(name: "vframe")
    d.fragmentFunction = lib.makeFunction(name: "fmain")
    d.colorAttachments[0].pixelFormat = .rgba32Float
    let pipeline = try device.makeRenderPipelineState(descriptor: d)
    let queue = try #require(device.makeCommandQueue())

    for turn in Orientation.all {
      let tw = turn.swapsAxes ? h : w, th = turn.swapsAxes ? w : h
      let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: tw, height: th, mipmapped: false)
      td.storageMode = .shared
      td.usage = [.renderTarget]
      let target = try #require(device.makeTexture(descriptor: td))
      let cmd = try #require(queue.makeCommandBuffer())
      let pass = MTLRenderPassDescriptor()
      pass.colorAttachments[0].texture = target
      pass.colorAttachments[0].loadAction = .clear
      pass.colorAttachments[0].storeAction = .store
      let enc = try #require(cmd.makeRenderCommandEncoder(descriptor: pass))
      enc.setRenderPipelineState(pipeline)
      var rect = SIMD4<Float>(-1, 1, 1, -1)
      var bits = UInt32(turn.rawValue)
      enc.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
      enc.setVertexBytes(&bits, length: MemoryLayout<UInt32>.size, index: 1)
      var overlay = CanvasOverlay(clipping: false)
      enc.setFragmentBytes(&overlay, length: MemoryLayout<CanvasOverlay>.size, index: 0)
      enc.setFragmentTexture(input, index: 0)
      enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
      enc.endEncoding()
      cmd.commit()
      cmd.waitUntilCompleted()
      var out = [SIMD4<Float>](repeating: .zero, count: tw * th)
      target.getBytes(&out, bytesPerRow: tw * 16, from: MTLRegionMake2D(0, 0, tw, th), mipmapLevel: 0)

      for y in 0..<h {
        for x in 0..<w {
          let p = turn.map(CGPoint(x: (Double(x) + 0.5) / Double(w), y: (Double(y) + 0.5) / Double(h)))
          let tx = Int(p.x * Double(tw)), ty = Int(p.y * Double(th))
          #expect(abs(out[ty * tw + tx].x - Float(y * w + x)) < 1e-3, "\(turn) pixel \(x),\(y)")
        }
      }
    }
  }
}
