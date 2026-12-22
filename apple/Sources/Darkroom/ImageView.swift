import AppKit
import DarktableKit
import Metal
import QuartzCore
import SwiftUI

/// the gray around the image, in linear light. equal channels: a tint here
/// shifts how the photo's colors are judged
let canvasBackdrop = 0.11

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VOut { float4 pos [[position]]; float2 uv; };

// a quad over rect (left, top, right, bottom in clip space), the texture
// stretched across it
vertex VOut vmain(uint vid [[vertex_id]], constant float4 &rect [[buffer(0)]]) {
  float2 t = float2(vid & 1, vid >> 1);
  VOut o;
  o.pos = float4(mix(rect.xy, rect.zw, t), 0, 1);
  o.uv = t;
  return o;
}

fragment half4 fmain(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
  constexpr sampler s(filter::linear, address::clamp_to_edge);
  return half4(tex.sample(s, in.uv));
}
"""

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
    return UploadedFrame(texture: tex, generation: frame.generation, region: frame.region)
  }
}

/// a texture is not used again after it is handed to the main thread
struct UploadedFrame: @unchecked Sendable {
  let texture: MTLTexture
  let generation: UInt64
  let region: FrameRegion
}

/// what the zoom commands can do now, for the menu bar
struct ZoomState: Equatable {
  var canZoomIn = false
  var canZoomOut = false
  var isActualSize = false
  var hasImage = false
}

/// shows frames on a CAMetalLayer in extended linear sRGB, so the OS does
/// the display transform, and lets the image be zoomed and panned. a
/// gesture moves the frames already on screen at once, on the GPU, and
/// asks the engine for the region it now shows at the new scale; that
/// frame replaces them when it arrives. the last frame of the whole image
/// stays underneath, so panning past a region shows the image, not gray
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
  /// the last frame of the whole image, and a zoomed region over it
  private var whole: UploadedFrame?
  private var detail: UploadedFrame?
  private let metalLayer = CAMetalLayer()

  /// the size in pixels the image should be rendered at
  var onPixelSize: ((CGSize) -> Void)?
  var onPresented: ((UInt64) -> Void)?
  /// the view changed: the engine should render this
  var onZoom: ((ZoomRequest) -> Void)?
  var onZoomState: ((ZoomState) -> Void)?
  private var textureGeneration: UInt64 = 0
  /// for benchmarks: frames shown, and the zoomed regions among them
  private(set) var framesShown = 0, regionsShown = 0
  var hasTexture: Bool { whole != nil || detail != nil }
  /// for benchmarks: the frame on top is at the canvas's resolution, not
  /// a draft
  var showsFullResolution: Bool {
    guard let f = detail ?? whole, let zoom else { return false }
    return f.region.scale >= zoom.scale * 0.99
  }
  /// for benchmarks: the frame on top, its size and scale
  var shownFrame: String {
    guard let f = detail ?? whole else { return "-" }
    return "\(f.texture.width)x\(f.texture.height) px at scale \(String(format: "%.3f", f.region.scale))"
  }

  /// nil until a frame tells the image's size
  private(set) var zoom: CanvasZoom?
  private var canvas: CGSize { metalLayer.drawableSize }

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

  // canvas coordinates run down from the top left, as images do
  override var isFlipped: Bool { true }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    layout()
  }

  override func layout() {
    super.layout()
    let scale = window?.backingScaleFactor ?? 2
    metalLayer.contentsScale = scale
    let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    guard size.width > 0, size.height > 0 else { return }
    metalLayer.drawableSize = size
    onPixelSize?(size)
    if var z = zoom, z.canvas != size {
      z.resize(canvas: size)
      update(z)
    }
    draw()
  }

  func show(_ frame: UploadedFrame) {
    framesShown += 1
    if !frame.region.isWhole { regionsShown += 1 }
    if frame.region.isWhole {
      whole = frame
      detail = nil
    } else {
      detail = frame
    }
    textureGeneration = frame.generation
    // the image's size is known from its first frame, and changes with a
    // crop
    let size = frame.region.imageSize
    if size.width > 0, size.height > 0 {
      if var z = zoom {
        if z.image != size {
          z.resize(image: size)
          update(z)
        }
      } else {
        update(CanvasZoom(canvas: canvas, image: size))
      }
    }
    // during a gesture the display link draws: a draw of its own here too
    // ran out of drawables, and nextDrawable() held the main thread for a
    // refresh (16 ms). otherwise at once, which is sooner
    if gestureDrawing { setNeedsRedraw() } else { draw() }
  }

  /// a new image: it opens fitted, and nothing of the last one is shown
  /// zoomed
  func reset() {
    zoom = nil
    detail = nil
    onZoomState?(ZoomState())
  }

  // MARK: zooming

  /// change the view: drawn at the next display refresh, and asked of the
  /// engine
  private func update(_ z: CanvasZoom) {
    let old = zoom
    zoom = z
    guard z != old else { return }
    if old?.request != z.request { onZoom?(z.request) }
    if old?.fitting != z.fitting { window?.invalidateCursorRects(for: self) }
    onZoomState?(ZoomState(canZoomIn: z.canZoomIn, canZoomOut: z.canZoomOut,
                           isActualSize: z.isActualSize, hasImage: true))
    setNeedsRedraw()
  }

  private func change(_ body: (inout CanvasZoom) -> Void) {
    guard var z = zoom else { return }
    body(&z)
    update(z)
  }

  func zoomIn() { change { $0.zoomIn() } }
  func zoomOut() { change { $0.zoomOut() } }
  func zoomToFit() { change { $0.fit() } }
  func actualSize() { change { $0.actualSize() } }
  /// what a pinch and a two-finger scroll do, in canvas pixels
  func zoom(by factor: Double, about p: CGPoint) { change { $0.zoom(by: factor, about: p) } }
  func pan(by delta: CGVector) { change { $0.pan(by: delta) } }

  /// an event's position in canvas pixels
  private func canvasPoint(_ event: NSEvent) -> CGPoint {
    let p = convert(event.locationInWindow, from: nil)
    let scale = metalLayer.contentsScale
    return CGPoint(x: p.x * scale, y: p.y * scale)
  }

  // pinch. macOS sends no momentum for it, so the zoom stops on release
  override func magnify(with event: NSEvent) {
    zoom(by: CanvasZoom.pinchFactor(event.magnification), about: canvasPoint(event))
  }

  // two-finger double tap
  override func smartMagnify(with event: NSEvent) {
    let p = canvasPoint(event)
    change { $0.punch(at: p) }
  }

  // two-finger scroll pans, as content follows the fingers; with Option
  // or Command a mouse wheel zooms about the pointer
  override func scrollWheel(with event: NSEvent) {
    guard zoom != nil else { return super.scrollWheel(with: event) }
    let scale = metalLayer.contentsScale
    if event.modifierFlags.contains(.option) || event.modifierFlags.contains(.command) {
      let p = canvasPoint(event)
      let steps = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 50 : event.scrollingDeltaY / 5
      zoom(by: exp(steps), about: p)
      return
    }
    // a wheel scrolls in lines
    let unit = event.hasPreciseScrollingDeltas ? scale : scale * 16
    pan(by: CGVector(dx: event.scrollingDeltaX * unit, dy: event.scrollingDeltaY * unit))
  }

  private var dragFrom: CGPoint?

  // a double-click punches in and out; a drag pans a zoomed image
  override func mouseDown(with event: NSEvent) {
    if event.clickCount == 2 {
      let p = canvasPoint(event)
      change { $0.punch(at: p) }
      dragFrom = nil
      return
    }
    dragFrom = canvasPoint(event)
    if zoom?.fitting == false { NSCursor.closedHand.push() }
  }

  override func mouseDragged(with event: NSEvent) {
    guard let from = dragFrom else { return }
    let p = canvasPoint(event)
    dragFrom = p
    pan(by: CGVector(dx: p.x - from.x, dy: p.y - from.y))
  }

  override func mouseUp(with event: NSEvent) {
    if dragFrom != nil, zoom?.fitting == false { NSCursor.pop() }
    dragFrom = nil
  }

  override func resetCursorRects() {
    if let zoom, !zoom.fitting { addCursorRect(bounds, cursor: .openHand) }
  }

  // MARK: drawing

  // redraws for gestures wait for the display's refresh, so several events
  // in one refresh draw once
  private lazy var link: CADisplayLink = {
    let link = displayLink(target: self, selector: #selector(refresh))
    link.add(to: .main, forMode: .common)
    return link
  }()
  private var needsRedraw = false
  private var gestureDrawing: Bool { needsRedraw || !link.isPaused }

  private func setNeedsRedraw() {
    needsRedraw = true
    link.isPaused = false
  }

  @objc private func refresh(_ link: CADisplayLink) {
    guard needsRedraw else {
      link.isPaused = true
      return
    }
    needsRedraw = false
    draw()
  }

  /// where a frame lies on the canvas, in clip space
  private func clipRect(_ frame: UploadedFrame, _ z: CanvasZoom) -> SIMD4<Float> {
    let r = z.canvasRect(frame.region.imageRect)
    let w = canvas.width, h = canvas.height
    return SIMD4(Float(r.minX / w * 2 - 1), Float(1 - r.minY / h * 2),
                 Float(r.maxX / w * 2 - 1), Float(1 - r.maxY / h * 2))
  }

  /// for benchmarks: the longest nextDrawable() kept the main thread
  static var worstDrawableWait = Duration.zero
  /// drawables handed out and not yet presented. the layer has three;
  /// asking for one more blocks until one comes back, which takes a
  /// refresh or longer while darktable's OpenCL pass has the GPU
  private var drawablesOut = 0

  private func draw() {
    // no drawable to spare: draw at the next refresh instead of waiting
    guard drawablesOut < metalLayer.maximumDrawableCount - 1 else {
      setNeedsRedraw()
      return
    }
    let t0 = ContinuousClock.now
    let d = metalLayer.nextDrawable()
    Self.worstDrawableWait = max(Self.worstDrawableWait, .now - t0)
    guard let drawable = d,
          let cmd = queue.makeCommandBuffer() else { return }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: canvasBackdrop, green: canvasBackdrop, blue: canvasBackdrop, alpha: 1)
    pass.colorAttachments[0].storeAction = .store
    let enc = cmd.makeRenderCommandEncoder(descriptor: pass)!
    if let zoom {
      enc.setRenderPipelineState(pipeline)
      for frame in [whole, detail].compactMap({ $0 }) {
        var rect = clipRect(frame, zoom)
        enc.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
        enc.setFragmentTexture(frame.texture, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
      }
    }
    enc.endEncoding()
    let generation = textureGeneration
    cmd.addScheduledHandler { [weak self] _ in
      DispatchQueue.main.async { self?.onPresented?(generation) }
    }
    drawablesOut += 1
    drawable.addPresentedHandler { [weak self] _ in
      DispatchQueue.main.async { self?.drawablesOut -= 1 }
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
