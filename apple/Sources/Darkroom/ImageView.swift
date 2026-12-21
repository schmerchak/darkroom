import AppKit
import DarktableKit
import Metal
import QuartzCore
import SwiftUI

/// the gray around the image, in linear light. equal channels: a tint here
/// shifts how the photo's colors are judged
let canvasBackdrop = 0.11

private let shaderSource = """
#define BACKDROP \(canvasBackdrop)
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 pos [[position]]; float2 uv; };

// one triangle covering the viewport; uv maps the image aspect-fit into it
vertex VOut vmain(uint vid [[vertex_id]], constant float2 &scale [[buffer(0)]]) {
  float2 p = float2((vid << 1) & 2, vid & 2);
  VOut o;
  o.pos = float4(p * 2.0 - 1.0, 0, 1);
  float2 uv = float2(p.x, 1.0 - p.y);
  o.uv = (uv - 0.5) / scale + 0.5;
  return o;
}

fragment half4 fmain(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
  constexpr sampler s(filter::linear);
  if(any(in.uv < 0.0) || any(in.uv > 1.0)) return half4(BACKDROP, BACKDROP, BACKDROP, 1);
  return half4(tex.sample(s, in.uv));
}
"""

/// shows frames on a CAMetalLayer in extended linear sRGB, so the OS does
/// the display transform. redraws from the last texture immediately on
/// resize; a new render arrives later
/// makes textures from frames on the render thread
final class FrameUploader: @unchecked Sendable {
  let device: MTLDevice
  init(device: MTLDevice) { self.device = device }

  func texture(for frame: Frame) -> UploadedFrame? {
    let d = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .rgba32Float, width: frame.width, height: frame.height, mipmapped: false)
    d.usage = .shaderRead
    d.storageMode = .shared
    guard let tex = device.makeTexture(descriptor: d), let base = frame.pixels.baseAddress else { return nil }
    tex.replace(region: MTLRegionMake2D(0, 0, frame.width, frame.height), mipmapLevel: 0,
                withBytes: base, bytesPerRow: frame.width * 16)
    return UploadedFrame(texture: tex, generation: frame.generation)
  }
}

/// a texture is not used again after it is handed to the main thread
struct UploadedFrame: @unchecked Sendable {
  let texture: MTLTexture
  let generation: UInt64
}

final class MetalImageView: NSView {
  private let device = MTLCreateSystemDefaultDevice()!
  lazy var uploader = FrameUploader(device: device)
  private lazy var queue = device.makeCommandQueue()!
  private lazy var pipeline: MTLRenderPipelineState = {
    let lib = try! device.makeLibrary(source: shaderSource, options: nil)
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = lib.makeFunction(name: "vmain")
    d.fragmentFunction = lib.makeFunction(name: "fmain")
    d.colorAttachments[0].pixelFormat = .rgba16Float
    return try! device.makeRenderPipelineState(descriptor: d)
  }()
  private var texture: MTLTexture?
  private let metalLayer = CAMetalLayer()

  /// the size in pixels the image should be rendered at
  var onPixelSize: ((CGSize) -> Void)?
  var onPresented: ((UInt64) -> Void)?
  private var textureGeneration: UInt64 = 0
  var hasTexture: Bool { texture != nil }

  override init(frame: NSRect) {
    super.init(frame: frame)
    metalLayer.device = device
    metalLayer.pixelFormat = .rgba16Float
    metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
    metalLayer.wantsExtendedDynamicRangeContent = true
    metalLayer.framebufferOnly = true
    wantsLayer = true
    layer = metalLayer
  }

  required init?(coder: NSCoder) { fatalError() }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    layout()
  }

  override func layout() {
    super.layout()
    let scale = window?.backingScaleFactor ?? 2
    metalLayer.contentsScale = scale
    let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
    guard size.width > 0, size.height > 0 else { return }
    metalLayer.drawableSize = size
    onPixelSize?(size)
    draw()
  }

  func show(_ frame: UploadedFrame) {
    texture = frame.texture
    textureGeneration = frame.generation
    draw()
  }

  private func draw() {
    guard let drawable = metalLayer.nextDrawable(),
          let cmd = queue.makeCommandBuffer() else { return }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: canvasBackdrop, green: canvasBackdrop, blue: canvasBackdrop, alpha: 1)
    pass.colorAttachments[0].storeAction = .store
    let enc = cmd.makeRenderCommandEncoder(descriptor: pass)!
    if let texture {
      // aspect fit: the fraction of the drawable the image covers per axis
      let dw = Float(metalLayer.drawableSize.width), dh = Float(metalLayer.drawableSize.height)
      let fit = min(dw / Float(texture.width), dh / Float(texture.height))
      var scale = SIMD2<Float>(Float(texture.width) * fit / dw, Float(texture.height) * fit / dh)
      enc.setRenderPipelineState(pipeline)
      enc.setVertexBytes(&scale, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
      enc.setFragmentTexture(texture, index: 0)
      enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
    enc.endEncoding()
    let generation = textureGeneration
    cmd.addScheduledHandler { [weak self] _ in
      DispatchQueue.main.async { self?.onPresented?(generation) }
    }
    cmd.present(drawable)
    cmd.commit()
  }
}

struct ImageView: NSViewRepresentable {
  let model: EditorModel

  func makeNSView(context: Context) -> MetalImageView {
    let view = MetalImageView(frame: .zero)
    model.attach(view)
    return view
  }

  func updateNSView(_ nsView: MetalImageView, context: Context) {}
}
