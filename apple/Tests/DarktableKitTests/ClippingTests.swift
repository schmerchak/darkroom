import Metal
import Testing
@testable import DarktableKit

struct ClippingTests {
  @Test func anyChannelNearWhiteIsAClippedHighlight() {
    #expect(DisplayClipping.mark(1, 0.2, 0.2) == .highlight)
    #expect(DisplayClipping.mark(0.2, 0.996, 0.2) == .highlight)
    #expect(DisplayClipping.mark(0.2, 0.2, 3) == .highlight)
    // 254 of 255 in sRGB: nearly white, so marked though it does not clip
    #expect(DisplayClipping.mark(0.995, 0.995, 0.995) == .highlight)
    // 250 of 255 is the first code marked, 249 is not
    #expect(DisplayClipping.mark(0.2, 0.956, 0.2) == .highlight)
    #expect(DisplayClipping.mark(0.955, 0.955, 0.955) == .none)
    #expect(DisplayClipping.mark(0.9473, 0.9473, 0.9473) == .none)
    #expect(abs(DisplayClipping.highlight - 0.955973) < 1e-5)
  }

  @Test func onlyEveryChannelAtBlackIsACrushedShadow() {
    #expect(DisplayClipping.mark(0, 0, 0) == .shadow)
    // out of gamut below zero is black too
    #expect(DisplayClipping.mark(-0.01, 0.0001, 0) == .shadow)
    // a saturated color with two channels at zero still has detail
    #expect(DisplayClipping.mark(0.3, 0, 0) == .none)
    // 0 of 255 in sRGB, and darktable's default of -12.69 EV, are both
    // about 1.5e-4
    #expect(DisplayClipping.mark(1.6e-4, 1.6e-4, 1.6e-4) == .none)
    #expect(DisplayClipping.mark(1.5e-4, 1.5e-4, 1.5e-4) == .shadow)
    #expect(abs(DisplayClipping.shadow - exp2(-12.69)) < 1e-6)
  }

  @Test func aHighlightWinsOverAShadow() {
    #expect(DisplayClipping.mark(1, 0, 0) == .highlight)
  }

  /// the canvas's fragment shader marks the same pixels as mark(), and
  /// leaves the frame alone when clipping is off
  @Test func theShaderMarksAsMarkDoes() throws {
    let samples: [SIMD4<Float>] = [
      [1, 0.2, 0.2, 1], [0.5, 0.5, 0.5, 1], [0, 0, 0, 1], [0.3, 0, 0, 1],
      [0.995, 0.995, 0.995, 1], [0.996, 0.5, 0.5, 1], [0.955, 0.955, 0.955, 1], [0.2, 0.957, 0.2, 1], [1.5e-4, 1.5e-4, 1.5e-4, 1], [-0.01, 0, 0, 1], [0.2, 0.2, 1.5, 1],
    ]
    let on = try render(samples, clipping: true)
    let off = try render(samples, clipping: false)
    for (i, c) in samples.enumerated() {
      let expected: SIMD4<Float> = switch DisplayClipping.mark(c.x, c.y, c.z) {
      case .highlight: DisplayClipping.highlightColor
      case .shadow: DisplayClipping.shadowColor
      case .none: c
      }
      #expect(close(on[i], expected), "pixel \(i) \(c): \(on[i])")
      #expect(close(off[i], c), "pixel \(i) \(c) unmarked: \(off[i])")
    }
  }

  /// the raw mask marks a canvas pixel where any image pixel under it is
  /// clipped, at 1:1 and drawn smaller, and leaves the rest alone
  @Test func theRawMaskMarksWhatItCovers() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let mask: [UInt8] = [0, 0, 0, 255, 0, 0, 0, 0]
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 8, height: 1, mipmapped: true)
    let tex = try #require(device.makeTexture(descriptor: d))
    tex.replace(region: MTLRegionMake2D(0, 0, 8, 1), mipmapLevel: 0, withBytes: mask, bytesPerRow: 8)
    let queue = try #require(device.makeCommandQueue())
    let cmd = try #require(queue.makeCommandBuffer())
    let blit = try #require(cmd.makeBlitCommandEncoder())
    blit.generateMipmaps(for: tex)
    blit.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()

    let full = try draw("fraw", tex, width: 8)
    for i in 0..<8 {
      #expect(close(full[i], mask[i] != 0 ? RawClipping.color : .zero), "pixel \(i): \(full[i])")
    }
    let quarter = try draw("fraw", tex, width: 2)
    #expect(close(quarter[0], RawClipping.color))
    #expect(close(quarter[1], .zero))
  }

  private func close(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Bool {
    // the target is half floats
    (0..<4).allSatisfy { abs(a[$0] - b[$0]) <= max(1e-3, abs(b[$0]) * 1e-3) }
  }

  /// draws a row of pixels through the canvas's shaders into a target of
  /// the same size, so each sample lands on its own pixel
  private func render(_ pixels: [SIMD4<Float>], clipping: Bool) throws -> [SIMD4<Float>] {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let n = pixels.count
    let src = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: n, height: 1, mipmapped: false)
    src.storageMode = .shared
    let input = try #require(device.makeTexture(descriptor: src))
    input.replace(region: MTLRegionMake2D(0, 0, n, 1), mipmapLevel: 0, withBytes: pixels, bytesPerRow: n * 16)
    return try draw("fmain", input, width: n, clipping: clipping)
  }

  /// a texture drawn by one of the canvas's fragment shaders across a
  /// target one pixel high, cleared to zero
  private func draw(_ fragment: String, _ input: MTLTexture, width n: Int, clipping: Bool = false) throws
    -> [SIMD4<Float>]
  {
    let device = input.device
    let lib = try device.makeLibrary(source: CanvasShader.source, options: nil)
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = lib.makeFunction(name: "vmain")
    d.fragmentFunction = lib.makeFunction(name: fragment)
    d.colorAttachments[0].pixelFormat = .rgba32Float
    let pipeline = try device.makeRenderPipelineState(descriptor: d)

    let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: n, height: 1, mipmapped: false)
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
    var rect = SIMD4<Float>(-1, 1, 1, -1)
    enc.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
    var overlay = CanvasOverlay(clipping: clipping)
    enc.setFragmentBytes(&overlay, length: MemoryLayout<CanvasOverlay>.size, index: 0)
    enc.setFragmentTexture(input, index: 0)
    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    enc.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()

    var out = [SIMD4<Float>](repeating: .zero, count: n)
    target.getBytes(&out, bytesPerRow: n * 16, from: MTLRegionMake2D(0, 0, n, 1), mipmapLevel: 0)
    return out
  }
}
