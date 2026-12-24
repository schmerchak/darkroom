import CoreGraphics
import Metal
import Testing
@testable import DarktableKit

/// the pick outline drawn where its area lies, off the pixel grid
struct PickOutlineDrawTests {
  private let width = 40, height = 30

  /// light and dark coverage of every pixel of a width x height canvas
  private func covers(_ r: CGRect, line: CGFloat = 2, dash: CGFloat = 0) -> (dark: [CGFloat], light: [CGFloat]) {
    let rings = PickOutline.rings(r, width: line)
    var dark = [CGFloat](repeating: 0, count: width * height), light = dark
    for y in 0..<height {
      for x in 0..<width {
        for (i, bar) in rings.enumerated() {
          let c = PickOutline.coverage(bar, dash: dash, x: x, y: y)
          if i < 4 { dark[y * width + x] += c } else { light[y * width + x] += c }
        }
      }
    }
    return (dark, light)
  }

  @Test func coverageAddsUpToTheOutlinesAreaAtAnyOffset() {
    for f in stride(from: 0.0, through: 1.0, by: 0.1) {
      let r = CGRect(x: 10 + f, y: 8 + f * 0.7, width: 17.3, height: 11.6)
      let solid = covers(r)
      let lightArea: CGFloat = 17.3 * 11.6 - 13.3 * 7.6, darkArea: CGFloat = 21.3 * 15.6 - 17.3 * 11.6
      let light: CGFloat = solid.light.reduce(0, +), dark: CGFloat = solid.dark.reduce(0, +)
      #expect(abs(light - lightArea) < 1e-9)
      #expect(abs(dark - darkArea) < 1e-9)
      // dashed: as much as each bar cut into dashes and gaps, a dash first
      let dashed = covers(r, dash: 8)
      let area: CGFloat = PickOutline.rings(r, width: 2).map { bar in
        let long = max(bar.width, bar.height), short = min(bar.width, bar.height)
        return stride(from: 0, to: long, by: 16).map { min(8, long - $0) }.reduce(0, +) * short
      }.reduce(0, +)
      let drawn: CGFloat = dashed.dark.reduce(0, +) + dashed.light.reduce(0, +)
      #expect(abs(drawn - area) < 1e-9)
      // the outer corner is drawn
      #expect(dashed.dark[Int(r.minY - 2) * width + Int(r.minX - 2)] > 0)
      // no pixel is covered more than once
      #expect(zip(solid.dark, solid.light).allSatisfy { $0 + $1 <= 1 + 1e-9 })
    }
  }

  /// the left side's light line, weighted by coverage across a row: it
  /// moves as the area does, by tenths of a pixel, not in whole steps
  @Test func theOutlineMovesWithItsAreaByFractionsOfAPixel() {
    func leftEdge(_ r: CGRect) -> CGFloat {
      let light = covers(r).light
      let y = 15
      var sum: CGFloat = 0, weighted: CGFloat = 0
      for x in 0..<20 {
        sum += light[y * width + x]
        weighted += light[y * width + x] * (CGFloat(x) + 0.5)
      }
      return weighted / sum
    }
    let start = leftEdge(CGRect(x: 6, y: 5, width: 25, height: 20))
    for k in 1...20 {
      let d = CGFloat(k) * 0.1
      let at = leftEdge(CGRect(x: 6 + d, y: 5, width: 25, height: 20))
      #expect(abs(at - start - d) < 1e-9, "offset \(d): moved \(at - start)")
    }
  }

  /// on the pixel grid the outline is as crisp as it was snapped; off it,
  /// each edge of a line spreads over one more pixel, no further
  @Test func aHairlineStaysCrisp() {
    let on = covers(CGRect(x: 10, y: 8, width: 17, height: 11))
    #expect((on.dark + on.light).allSatisfy { $0 == 0 || $0 == 1 })
    let off = covers(CGRect(x: 10.3, y: 8, width: 17, height: 11))
    let row = 14  // through the middle, across the left and right sides
    let lit = (0..<width).filter { off.light[row * width + $0] > 0 }
    #expect(lit == [10, 11, 12, 25, 26, 27])
    #expect(abs(off.light[row * width + 10] - 0.7) < 1e-9)
    #expect(off.light[row * width + 11] == 1)
    #expect(abs(off.light[row * width + 12] - 0.3) < 1e-9)
  }

  @Test func theShaderDrawsWhatShadeComputes() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    for dash: Float in [0, 8] {
      let r = CGRect(x: 7.37, y: 6.81, width: 22.45, height: 14.2)
      let rings = PickOutline.rings(r, width: 2)
      let style = PickOutline.Style(dash: dash)
      let gpu = try draw(device, rings, style)
      for y in 0..<height {
        for x in 0..<width {
          let want = PickOutline.shade(rings, style, x: x, y: y)
          let got = gpu[y * width + x]
          // straight alpha over a cleared target: the target holds
          // rgb * a (blended over zero) and a
          let expect = SIMD4(want.x * want.w, want.y * want.w, want.z * want.w, want.w)
          #expect((0..<4).allSatisfy { abs(got[$0] - expect[$0]) < 2e-3 },
                  "dash \(dash) pixel \(x),\(y): \(got) vs \(expect)")
        }
      }
    }
  }

  /// the outline drawn by foutline, blended as the canvas does, over a
  /// canvas cleared to zero
  private func draw(_ device: MTLDevice, _ rings: [CGRect], _ style: PickOutline.Style) throws -> [SIMD4<Float>] {
    let lib = try device.makeLibrary(source: CanvasShader.source, options: nil)
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = lib.makeFunction(name: "vmain")
    d.fragmentFunction = lib.makeFunction(name: "foutline")
    let color = try #require(d.colorAttachments[0])
    color.pixelFormat = .rgba32Float
    color.isBlendingEnabled = true
    color.sourceRGBBlendFactor = .sourceAlpha
    color.destinationRGBBlendFactor = .oneMinusSourceAlpha
    color.sourceAlphaBlendFactor = .one
    color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    let pipeline = try device.makeRenderPipelineState(descriptor: d)

    let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width, height: height,
                                                      mipmapped: false)
    td.storageMode = .shared
    td.usage = [.renderTarget]
    let target = try #require(device.makeTexture(descriptor: td))
    let queue = try #require(device.makeCommandQueue())
    let cmd = try #require(queue.makeCommandBuffer())
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    pass.colorAttachments[0].storeAction = .store
    let enc = try #require(cmd.makeRenderCommandEncoder(descriptor: pass))
    enc.setRenderPipelineState(pipeline)
    var bars = rings.map { SIMD4<Float>(Float($0.minX), Float($0.minY), Float($0.maxX), Float($0.maxY)) }
    var style = style
    enc.setFragmentBytes(&bars, length: MemoryLayout<SIMD4<Float>>.stride * bars.count, index: 0)
    enc.setFragmentBytes(&style, length: MemoryLayout<PickOutline.Style>.stride, index: 1)
    var rect = SIMD4<Float>(-1, 1, 1, -1)
    enc.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    enc.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()
    var out = [SIMD4<Float>](repeating: .zero, count: width * height)
    target.getBytes(&out, bytesPerRow: width * 16, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    return out
  }
}
