import AppKit
import DarktableKit
import Metal
import QuartzCore
import SwiftUI

/// makes textures from frames on the render thread, and from raw clipping
/// masks on a worker
final class FrameUploader: @unchecked Sendable {
  let device: MTLDevice
  private let queue: MTLCommandQueue?
  /// a frame's mipmaps are ready: called on the GPU's completion thread
  private let onMipmaps: @Sendable () -> Void

  init(device: MTLDevice, onMipmaps: @escaping @Sendable () -> Void = {}) {
    self.device = device
    queue = device.makeCommandQueue()
    self.onMipmaps = onMipmaps
  }

  /// the mask with its mipmaps, which the canvas reads drawing the image
  /// smaller than its pixels. it waits for the GPU to make them
  func texture(for mask: RawClippingMask) -> RawClippingTexture? {
    let d = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .r8Unorm, width: mask.width, height: mask.height, mipmapped: true)
    d.usage = .shaderRead
    d.storageMode = .private
    let staging = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .r8Unorm, width: mask.width, height: mask.height, mipmapped: false)
    staging.storageMode = .shared
    guard let tex = device.makeTexture(descriptor: d), let base = mask.pixels.baseAddress,
          let upload = device.makeTexture(descriptor: staging),
          let cmd = queue?.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder()
    else { return nil }
    upload.replace(region: MTLRegionMake2D(0, 0, mask.width, mask.height), mipmapLevel: 0,
                   withBytes: base, bytesPerRow: mask.width)
    blit.copy(from: upload, to: tex)
    blit.generateMipmaps(for: tex)
    blit.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()
    return RawClippingTexture(texture: tex, geometry: mask.geometry,
                              size: CGSize(width: mask.width, height: mask.height))
  }

  /// the frame's pixels, at once, and its mipmaps for drawing it smaller,
  /// made on the GPU afterwards: nothing waits for them, and the canvas
  /// reads only the full-size level until they are done
  func texture(for frame: Frame) -> UploadedFrame? {
    let d = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .rgba32Float, width: frame.width, height: frame.height, mipmapped: true)
    d.usage = .shaderRead
    d.storageMode = .shared
    guard let tex = device.makeTexture(descriptor: d), let base = frame.pixels.baseAddress else { return nil }
    tex.replace(region: MTLRegionMake2D(0, 0, frame.width, frame.height), mipmapLevel: 0,
                withBytes: base, bytesPerRow: frame.width * 16)
    let mipmaps = Mipmaps()
    if tex.mipmapLevelCount > 1, let cmd = queue?.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() {
      blit.generateMipmaps(for: tex)
      blit.endEncoding()
      let ready = onMipmaps
      cmd.addCompletedHandler { _ in
        mipmaps.done.set()
        ready()
      }
      cmd.commit()
    }
    return UploadedFrame(texture: tex, generation: frame.generation, region: frame.region,
                         geometry: frame.geometry, orientation: frame.orientation, crop: frame.crop,
                         mipmaps: mipmaps)
  }
}

/// whether a frame's mipmaps have been made
final class Mipmaps: Sendable {
  let done = ManagedAtomicFlag()
}

/// a texture is not used again after it is handed to the main thread
struct UploadedFrame: @unchecked Sendable {
  let texture: MTLTexture
  let generation: UInt64
  let region: FrameRegion
  let geometry: UInt64
  let orientation: Orientation
  /// where the crop lies, for a frame rendered in crop mode
  let crop: CropFrame?
  let mipmaps: Mipmaps

  var canvasFrame: CanvasFrame {
    CanvasFrame(texture: texture, region: region, orientation: orientation,
                levels: mipmaps.done.isSet ? texture.mipmapLevelCount : 1)
  }
}

/// where the sensor clipped, over the whole image, for frames of one
/// geometry
struct RawClippingTexture: @unchecked Sendable {
  let texture: MTLTexture
  let geometry: UInt64
  let size: CGSize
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
  lazy var uploader = FrameUploader(device: device) { [weak self] in
    DispatchQueue.main.async { self?.mipmapsMade() }
  }
  private lazy var queue = device.makeCommandQueue()!
  private lazy var imageRenderer = try! CanvasImageRenderer(device: device, pixelFormat: .rgba16Float)
  private lazy var rawPipeline: MTLRenderPipelineState = {
    let lib = try! device.makeLibrary(source: CanvasShader.source, options: nil)
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = lib.makeFunction(name: "vframe")
    d.fragmentFunction = lib.makeFunction(name: "fraw")
    d.colorAttachments[0].pixelFormat = .rgba16Float
    return try! device.makeRenderPipelineState(descriptor: d)
  }()
  private lazy var outlinePipeline: MTLRenderPipelineState = {
    let lib = try! device.makeLibrary(source: CanvasShader.source, options: nil)
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = lib.makeFunction(name: "vmain")
    d.fragmentFunction = lib.makeFunction(name: "foutline")
    let color = d.colorAttachments[0]!
    color.pixelFormat = .rgba16Float
    color.isBlendingEnabled = true
    color.sourceRGBBlendFactor = .sourceAlpha
    color.destinationRGBBlendFactor = .oneMinusSourceAlpha
    color.sourceAlphaBlendFactor = .one
    color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    return try! device.makeRenderPipelineState(descriptor: d)
  }()
  /// the last frame of the whole image, and a zoomed region over it
  private var whole: UploadedFrame?
  private var detail: UploadedFrame?
  private let metalLayer = CAMetalLayer()
  /// mark clipped highlights and crushed shadows (DisplayClipping). the
  /// frames on screen are drawn again, not rendered again
  var showClipping = false {
    didSet { if showClipping != oldValue { setNeedsRedraw() } }
  }
  /// the gray around the image: the pass is cleared to it and the image's
  /// edges blend with it, so both must be the one value
  var background = CanvasBackground.standard {
    didSet { if background != oldValue { setNeedsRedraw() } }
  }
  /// mark where the sensor clipped, from rawMask
  var showRawClipping = false {
    didSet { if showRawClipping != oldValue { setNeedsRedraw() } }
  }
  /// drawn over frames of its geometry only: a crop or rotation not yet
  /// mapped would put it in the wrong place
  var rawMask: RawClippingTexture? {
    didSet { if showRawClipping { setNeedsRedraw() } }
  }
  /// the geometry of the frame on top, which the raw mask must match
  var shownGeometry: UInt64? { (detail ?? whole)?.geometry }
  /// the frame on top shows the image uncropped, with its crop here: what
  /// tells a frame of crop mode from one rendered before it was entered
  var shownCrop: CropFrame? { (detail ?? whole)?.crop }

  /// how the edit turns the image. a change turns the view at once, as
  /// Preview does: the frames on screen are drawn turned until frames
  /// rendered turned replace them, and a zoomed view keeps its scale on
  /// the same part of the picture
  var orientation = Orientation.none {
    didSet {
      guard orientation != oldValue else { return }
      if var z = zoom {
        z.turn(by: orientation.relative(to: oldValue))
        update(z)
      }
      setNeedsRedraw()
    }
  }

  /// a drag draws an area for a module to measure, instead of panning,
  /// and a double-click does not punch in. pinch and two-finger scroll
  /// still zoom and pan
  var picking = false {
    didSet {
      guard picking != oldValue else { return }
      if dragFrom != nil, zoom?.fitting == false { NSCursor.pop() }
      dragFrom = nil
      pickFrom = nil
      pickTo = nil
      window?.invalidateCursorRects(for: self)
      // the keyboard comes here: a search field that kept it took Esc
      // to clear itself
      if picking { window?.makeFirstResponder(self) }
      setNeedsRedraw()
    }
  }
  /// the window shows the image alone: the canvas takes the keyboard, so
  /// that Esc reaches it and brings the interface back
  var interfaceHidden = false {
    didSet {
      guard interfaceHidden != oldValue else { return }
      if interfaceHidden {
        window?.makeFirstResponder(self)
      } else if !picking, !cropping, window?.firstResponder === self {
        window?.makeFirstResponder(nil)
      }
    }
  }
  /// Esc while the interface is hidden: false when it was not
  var onEscape: (() -> Bool)?
  /// Esc while picking
  var onCancelPick: (() -> Void)?
  /// Return while picking: the whole image instead of an area
  var onPickWhole: (() -> Void)?
  /// crop mode: the canvas takes the keyboard, as it does while picking,
  /// so that Return and Esc reach it with the toolbar hidden too
  var cropping = false {
    didSet {
      guard cropping != oldValue else { return }
      if cropping {
        window?.makeFirstResponder(self)
      } else if !picking, !interfaceHidden, window?.firstResponder === self {
        window?.makeFirstResponder(nil)
      }
    }
  }
  /// Return (true) or Esc in crop mode: Done or Cancel
  var onEndCrop: ((Bool) -> Void)?

  override var acceptsFirstResponder: Bool { picking || interfaceHidden || cropping }

  // picking comes first: its prompt stays on the canvas with the interface
  // hidden, and Esc ends the pick before it shows the interface
  override func cancelOperation(_ sender: Any?) {
    if picking {
      onCancelPick?()
    } else if cropping {
      onEndCrop?(false)
    } else if onEscape?() != true {
      super.cancelOperation(sender)
    }
  }

  override func keyDown(with event: NSEvent) {
    if picking, event.keyCode == 36 || event.keyCode == 76 {
      onPickWhole?()
    } else if picking, event.keyCode == 53 {
      onCancelPick?()
    } else if cropping, event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 53 {
      onEndCrop?(event.keyCode != 53)
    } else if event.keyCode == 53, onEscape?() == true {
      // the interface is back
    } else {
      super.keyDown(with: event)
    }
  }
  /// an area was drawn, in fractions of the image's width and height
  var onPick: ((CGRect) -> Void)?
  /// areas picked before, in fractions of the image, shown faintly
  var pickedAreas: [CGRect] = [] {
    didSet { if pickedAreas != oldValue { setNeedsRedraw() } }
  }
  /// the area being drawn: where the drag started and where it is, in
  /// image pixels, so that a scroll during the drag keeps it on the image
  private var pickFrom: CGPoint?, pickTo: CGPoint?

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
    return "\(f.texture.width)x\(f.texture.height) px at scale \(String(format: "%.3f", f.region.scale)), from \(f.region.x),\(f.region.y) (\(String(format: "%.2f,%.2f", f.region.left, f.region.top))) of \(f.region.imageWidth)x\(f.region.imageHeight)"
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
    // crop. a frame rendered before a turn has the size from before it
    let size = frame.region.imageSize
    if size.width > 0, size.height > 0 {
      if var z = zoom {
        if z.image != size, frame.orientation == orientation {
          z.resize(image: size)
          update(z)
        }
      } else {
        var z = CanvasZoom(canvas: canvas, image: size)
        z.turn(by: orientation.relative(to: frame.orientation))
        update(z)
      }
    }
    // during a gesture the display link draws: a draw of its own here too
    // ran out of drawables, and nextDrawable() held the main thread for a
    // refresh (16 ms). otherwise at once, which is sooner
    if gestureDrawing { setNeedsRedraw() } else { draw() }
  }

  /// a frame on screen drawn smaller than its pixels looks better with
  /// its mipmaps, which have just been made
  private func mipmapsMade() {
    guard let zoom, let f = detail ?? whole, zoom.scale < f.region.scale * 0.999 else { return }
    setNeedsRedraw()
  }

  /// a new image: it opens fitted, and nothing of the last one is shown
  /// zoomed
  func reset() {
    zoom = nil
    detail = nil
    rawMask = nil
    picking = false
    pickedAreas = []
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

  // a double-click punches in and out; a drag pans a zoomed image, or
  // draws an area while picking
  override func mouseDown(with event: NSEvent) {
    // a click on the image leaves the search or a number field, so that
    // keys reach the canvas's shortcuts (J, ⇧J) again
    if !picking, !interfaceHidden, !cropping { window?.makeFirstResponder(nil) }
    if picking, let zoom {
      pickFrom = zoom.imagePoint(canvasPoint(event))
      pickTo = pickFrom
      return
    }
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
    if picking {
      guard pickFrom != nil, let zoom else { return }
      pickTo = zoom.imagePoint(canvasPoint(event))
      setNeedsRedraw()
      return
    }
    guard let from = dragFrom else { return }
    let p = canvasPoint(event)
    dragFrom = p
    pan(by: CGVector(dx: p.x - from.x, dy: p.y - from.y))
  }

  override func mouseUp(with event: NSEvent) {
    if picking {
      defer {
        pickFrom = nil
        pickTo = nil
        setNeedsRedraw()
      }
      guard let from = pickFrom, let zoom else { return }
      let to = zoom.imagePoint(canvasPoint(event))
      let r = zoom.imageRect(from: zoom.canvasPoint(from), to: zoom.canvasPoint(to))
      // a click, or a sliver: at least 3 canvas pixels each way
      guard r.width * zoom.scale >= 3, r.height * zoom.scale >= 3 else { return }
      onPick?(CGRect(x: r.minX / zoom.image.width, y: r.minY / zoom.image.height,
                     width: r.width / zoom.image.width, height: r.height / zoom.image.height))
      return
    }
    if dragFrom != nil, zoom?.fitting == false { NSCursor.pop() }
    dragFrom = nil
  }

  override func resetCursorRects() {
    if picking {
      addCursorRect(bounds, cursor: .crosshair)
    } else if let zoom, !zoom.fitting {
      addCursorRect(bounds, cursor: .openHand)
    }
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

  /// where a rectangle of the image lies on the canvas, in clip space
  private func clipRect(_ imageRect: CGRect, _ z: CanvasZoom) -> SIMD4<Float> {
    canvasClipRect(z.canvasRect(imageRect))
  }

  /// the areas picked before, dashed, and the one being drawn. a point
  /// wide each way, light inside dark
  private func drawPickAreas(_ enc: MTLRenderCommandEncoder, _ z: CanvasZoom) {
    let imageSize = z.image
    var areas = pickedAreas.map {
      (CGRect(x: $0.minX * imageSize.width, y: $0.minY * imageSize.height,
              width: $0.width * imageSize.width, height: $0.height * imageSize.height), true)
    }
    if let from = pickFrom, let to = pickTo {
      areas.append((z.imageRect(from: z.canvasPoint(from), to: z.canvasPoint(to)), false))
    }
    guard !areas.isEmpty else { return }
    let line = metalLayer.contentsScale
    enc.setRenderPipelineState(outlinePipeline)
    for (area, picked) in areas where !area.isEmpty {
      // where the area lies, not rounded to the pixel grid: the image
      // moves by fractions of a pixel, and the outline with it
      let r = z.canvasRect(area)
      var bars = PickOutline.rings(r, width: line).map {
        SIMD4<Float>(Float($0.minX), Float($0.minY), Float($0.maxX), Float($0.maxY))
      }
      var style = PickOutline.Style(dash: picked ? Float(PickOutline.dash * line) : 0)
      enc.setFragmentBytes(&bars, length: MemoryLayout<SIMD4<Float>>.stride * bars.count, index: 0)
      enc.setFragmentBytes(&style, length: MemoryLayout<PickOutline.Style>.stride, index: 1)
      var clip = canvasClipRect(r.insetBy(dx: -line - 1, dy: -line - 1))
      enc.setVertexBytes(&clip, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
      enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
  }

  /// a rectangle of the canvas, in device pixels, in clip space
  private func canvasClipRect(_ r: CGRect) -> SIMD4<Float> {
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
    encode(cmd, into: drawable.texture)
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

  /// the canvas as it would be drawn now, into an image instead of the
  /// screen: it needs neither the display nor a visible window. 8-bit
  /// sRGB, so values past white clip
  func snapshot() async -> CGImage? {
    let w = Int(canvas.width), h = Int(canvas.height)
    guard w > 0, h > 0 else { return nil }
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
    d.usage = .renderTarget
    d.storageMode = .shared
    guard let texture = device.makeTexture(descriptor: d), let cmd = queue.makeCommandBuffer() else { return nil }
    encode(cmd, into: texture)
    // waits for the GPU off the main thread
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      cmd.addCompletedHandler { _ in done.resume() }
      cmd.commit()
    }
    var half = [UInt16](repeating: 0, count: w * h * 4)
    texture.getBytes(&half, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                            | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
    guard let provider = CGDataProvider(data: Data(bytes: half, count: half.count * 2) as CFData),
          let image = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8,
                              space: linear, bitmapInfo: info, provider: provider, decode: nil,
                              shouldInterpolate: false, intent: .defaultIntent),
          let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage()
  }

  /// what the canvas shows, drawn into `target`
  private func encode(_ cmd: MTLCommandBuffer, into target: MTLTexture) {
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    let gray = Double(background.linear)
    pass.colorAttachments[0].clearColor = MTLClearColor(red: gray, green: gray, blue: gray, alpha: 1)
    pass.colorAttachments[0].storeAction = .store
    let enc = cmd.makeRenderCommandEncoder(descriptor: pass)!
    if let zoom {
      imageRenderer.draw(enc, canvas: canvas, zoom: zoom, orientation: orientation,
                         whole: whole?.canvasFrame, detail: detail?.canvasFrame,
                         overlay: CanvasOverlay(clipping: showClipping), backdrop: background.rgba)
      // a mask is of the frame on top's geometry, so it turns with it
      if showRawClipping, let mask = rawMask, let top = detail ?? whole, mask.geometry == top.geometry {
        let turn = orientation.relative(to: top.orientation)
        let size = turn.swapsAxes ? CGSize(width: mask.size.height, height: mask.size.width) : mask.size
        if size == zoom.image {
          enc.setRenderPipelineState(rawPipeline)
          var rect = clipRect(CGRect(origin: .zero, size: size), zoom)
          var bits = UInt32(turn.rawValue)
          enc.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
          enc.setVertexBytes(&bits, length: MemoryLayout<UInt32>.size, index: 1)
          enc.setFragmentTexture(mask.texture, index: 0)
          enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
      }
      drawPickAreas(enc, zoom)
    }
    enc.endEncoding()
  }
}

struct ImageView: NSViewRepresentable {
  let model: EditorModel
  var showClipping = false
  var showRawClipping = false
  var background = CanvasBackground.standard

  func makeNSView(context: Context) -> MetalImageView {
    let view = MetalImageView(frame: .zero)
    model.attach(view)
    return view
  }

  func updateNSView(_ nsView: MetalImageView, context: Context) {
    nsView.showClipping = showClipping
    nsView.showRawClipping = showRawClipping
    nsView.background = background
    model.showRawClipping(showRawClipping)
  }
}
