import CoreGraphics
import Metal
import Testing
@testable import DarktableKit

/// waits for a condition, and fails the test if it never comes. by turns and
/// not by the clock: among the whole suite the main actor can be taken for
/// longer than any time to wait, and what is waited for needs its turns too
func until(_ here: SourceLocation = #_sourceLocation, isolation: isolated (any Actor)? = #isolation,
           _ what: () -> Bool) async {
  for _ in 0..<12_000 where !what() { try? await Task.sleep(for: .milliseconds(5)) }
  #expect(what(), sourceLocation: here)
}

extension CurrentMarks {
  /// what was written and read has come back, and what that set off
  func settle() async {
    for _ in 0..<5 {
      await flushed()
      await Task { @MainActor in }.value
      try? await Task.sleep(for: .milliseconds(2))
    }
  }
}

func near(_ a: CGRect, _ b: CGRect, within: Double = 1e-6) -> Bool {
  abs(a.minX - b.minX) <= within && abs(a.minY - b.minY) <= within
    && abs(a.maxX - b.maxX) <= within && abs(a.maxY - b.maxY) <= within
}

/// the largest difference of any channel of any pixel
func largestDifference(_ a: Frame, _ b: Frame) -> Float {
  guard a.width == b.width, a.height == b.height else { return .infinity }
  return zip(a.pixels, b.pixels).reduce(0) { max($0, abs($1.0 - $1.1)) }
}

/// what `encode` draws into a float target cleared to `clear`
func offscreen(_ queue: MTLCommandQueue, width: Int, height: Int, clear: MTLClearColor = MTLClearColor(),
               _ encode: (MTLRenderCommandEncoder) -> Void) throws -> [SIMD4<Float>] {
  let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
  d.storageMode = .shared
  d.usage = [.renderTarget]
  let target = try #require(queue.device.makeTexture(descriptor: d))
  let cmd = try #require(queue.makeCommandBuffer())
  let pass = MTLRenderPassDescriptor()
  pass.colorAttachments[0].texture = target
  pass.colorAttachments[0].loadAction = .clear
  pass.colorAttachments[0].clearColor = clear
  pass.colorAttachments[0].storeAction = .store
  let enc = try #require(cmd.makeRenderCommandEncoder(descriptor: pass))
  encode(enc)
  enc.endEncoding()
  cmd.commit()
  cmd.waitUntilCompleted()
  var out = [SIMD4<Float>](repeating: .zero, count: width * height)
  target.getBytes(&out, bytesPerRow: width * 16, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
  return out
}

/// one of the canvas's fragment shaders by itself, over a target cleared to
/// zero, blended as the canvas does or not
struct ShaderDraw {
  let queue: MTLCommandQueue
  let pipeline: MTLRenderPipelineState

  init(_ fragment: String, blended: Bool = false) throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    queue = try #require(device.makeCommandQueue())
    let lib = try device.makeLibrary(source: CanvasShader.source, options: nil)
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = lib.makeFunction(name: "vmain")
    d.fragmentFunction = lib.makeFunction(name: fragment)
    let color = try #require(d.colorAttachments[0])
    color.pixelFormat = .rgba32Float
    if blended {
      color.isBlendingEnabled = true
      color.sourceRGBBlendFactor = .sourceAlpha
      color.destinationRGBBlendFactor = .oneMinusSourceAlpha
      color.sourceAlphaBlendFactor = .one
      color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    }
    pipeline = try device.makeRenderPipelineState(descriptor: d)
  }

  /// on `quad` in pixels, or everywhere. `set`: what the shader reads
  func draw(width: Int, height: Int, quad: CGRect? = nil, _ set: (MTLRenderCommandEncoder) -> Void) throws -> [SIMD4<Float>] {
    try offscreen(queue, width: width, height: height) { enc in
      enc.setRenderPipelineState(pipeline)
      set(enc)
      let w = Double(width), h = Double(height), q = quad ?? CGRect(x: 0, y: 0, width: w, height: h)
      // in clip space
      var rect = SIMD4<Float>(Float(q.minX / w * 2 - 1), Float(1 - q.minY / h * 2),
                              Float(q.maxX / w * 2 - 1), Float(1 - q.maxY / h * 2))
      enc.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
      enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
  }
}
