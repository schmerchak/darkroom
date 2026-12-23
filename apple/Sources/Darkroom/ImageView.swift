import AppKit
import DarktableKit
import Metal
import QuartzCore
import SwiftUI
import Synchronization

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
    guard let base = frame.pixels.baseAddress,
          let (tex, mipmaps) = texture(.rgba32Float, width: frame.width, height: frame.height, base,
                                       bytesPerRow: frame.width * 16) else { return nil }
    return UploadedFrame(texture: tex, generation: frame.generation, edit: frame.edit, region: frame.region,
                         geometry: frame.geometry, orientation: frame.orientation, crop: frame.crop,
                         cropInput: frame.cropInput, mipmaps: mipmaps)
  }

  /// a photo's preview, in the canvas's colors, for a photo whose longer side
  /// is about `side` pixels in full. off the main thread: 10-20 ms
  func texture(for preview: CGImage, side: Int?) -> UploadedFrame? {
    let w = preview.width, h = preview.height
    let info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue
      | CGBitmapInfo.byteOrder16Little.rawValue
    guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8,
                            space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, bitmapInfo: info) else { return nil }
    c.draw(preview, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let base = c.data, let (tex, mipmaps) = texture(.rgba16Float, width: w, height: h, base, bytesPerRow: w * 8)
    else { return nil }
    return previewFrame(tex, side: side, mipmaps: mipmaps)
  }

  /// the same of a large preview, which is a texture already
  func frame(of preview: LargePreview, side: Int?) -> UploadedFrame {
    let mipmaps = Mipmaps()
    mipmaps.done.set()
    return previewFrame(preview.texture, side: side, mipmaps: mipmaps)
  }

  private func previewFrame(_ tex: MTLTexture, side: Int?, mipmaps: Mipmaps) -> UploadedFrame {
    let w = tex.width, h = tex.height
    let scale = side.map { Double(max(w, h)) / Double(max($0, 1)) } ?? 1
    let region = FrameRegion(x: 0, y: 0, width: w, height: h, scale: scale, imageWidth: Int((Double(w) / scale).rounded()),
                             imageHeight: Int((Double(h) / scale).rounded()))
    return UploadedFrame(texture: tex, generation: 0, edit: 0, region: region, geometry: 0, orientation: .none, crop: nil,
                         cropInput: nil, mipmaps: mipmaps, isPreview: true)
  }

  private func texture(_ format: MTLPixelFormat, width: Int, height: Int, _ pixels: UnsafeRawPointer,
                       bytesPerRow: Int) -> (MTLTexture, Mipmaps)? {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: true)
    d.usage = .shaderRead
    d.storageMode = .shared
    guard let tex = device.makeTexture(descriptor: d) else { return nil }
    tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: bytesPerRow)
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
    return (tex, mipmaps)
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
  /// names what it shows (Frame.edit)
  let edit: UInt64
  let region: FrameRegion
  let geometry: UInt64
  var orientation: Orientation
  /// where the crop lies, for a frame rendered in crop mode
  let crop: CropFrame?
  /// crop's input as its pass laid it out (Frame.cropInput)
  let cropInput: (width: Double, height: Double)?
  let mipmaps: Mipmaps
  /// stands for a photo until its first render: turned as the photo is shown,
  /// whatever its orientation module says
  var isPreview = false

  var canvasFrame: CanvasFrame {
    CanvasFrame(texture: texture, region: region, orientation: orientation,
                levels: mipmaps.done.isSet ? texture.mipmapLevelCount : 1, fillsImage: isPreview)
  }
}

/// where the sensor clipped, over the whole image, for frames of one
/// geometry
struct RawClippingTexture: @unchecked Sendable {
  let texture: MTLTexture
  let geometry: UInt64
  let size: CGSize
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
  /// nil until they are made: the canvas draws nothing before then
  private var pipelines: CanvasPipelines?
  private var pipelinesLoad: Task<CanvasPipelines, Never>?
  /// the last frame of the whole image, and a zoomed region over it
  private var whole: UploadedFrame?
  private var detail: UploadedFrame?
  private let metalLayer = CAMetalLayer()
  /// the frames on screen, for the histogram
  var frames: [UploadedFrame] { [whole, detail].compactMap { $0 }.filter { !$0.isPreview } }
  /// the frame on top, once the photo has one
  private var top: UploadedFrame? { (detail ?? whole).flatMap { $0.isPreview ? nil : $0 } }

  /// frames kept from before (frames), in place of those on screen: the
  /// view stays where it is
  func show(_ frames: [UploadedFrame]) {
    guard let last = frames.last else { return }
    whole = frames.first { $0.region.isWhole }
    detail = last.region.isWhole ? nil : last
    textureGeneration = last.generation
    setNeedsRedraw()
  }
  /// mark clipped highlights and crushed shadows (DisplayClipping). the
  /// frames on screen are drawn again, not rendered again
  var markedClipping: ClippingEnds = [] {
    didSet { if markedClipping != oldValue { setNeedsRedraw() } }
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
  var shownGeometry: UInt64? { top?.geometry }
  /// the frame on top shows the image uncropped, with its crop here: what
  /// tells a frame of crop mode from one rendered before it was entered
  var shownCrop: CropFrame? { (detail ?? whole)?.crop }
  /// crop's input as the frame on top was laid out
  var shownCropInput: (width: Double, height: Double)? { (detail ?? whole)?.cropInput }
  /// how the frame on top was turned, which the canvas may be ahead of
  var shownFrameOrientation: Orientation? { (detail ?? whole)?.orientation }

  /// how the edit turns the image. a change turns the view at once, as
  /// Preview does: the frames on screen are drawn turned until frames
  /// rendered turned replace them, and a zoomed view keeps its scale on
  /// the same part of the picture
  var orientation = Orientation.none {
    didSet {
      guard orientation != oldValue else { return }
      if !isAdopting, var z = zoom {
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
      if cropDrag?.grab == .move { NSCursor.pop() }
      cropDrag = nil
      cropPointer = nil
      autoscrollAt = nil
      cropBox = nil
      cropBounds = nil
      cropPicture = nil
      cropHeldUntil = 0
      cropPreview = nil
      straightenGrid = false
      straightenArmed = false
      straightenLine = nil
      readout = nil
      guideHide?.cancel()
      guideShown = false
      nudgeCommit?.cancel()
      window?.invalidateCursorRects(for: self)
      setNeedsRedraw()
    }
  }

  // MARK: the crop box

  /// the crop's box as the canvas draws it, and the image it lies in, in
  /// image pixels (CropFrame's). it follows the frames of crop mode, but
  /// a drag moves it at once: nothing waits for the engine
  private(set) var cropBox: CGRect?
  private var cropBounds: CGRect?
  /// a turned picture's corners, which hold the box (Straighten.picture);
  /// nil while it is level, where the bounds do
  private var cropPicture: [CGPoint]?
  /// a drag of the box under way: what it holds, the box it started
  /// from, and where it started, in image pixels
  private var cropDrag: (grab: CropBox.Grab, start: CGRect, from: CGPoint)?
  /// a box moved here and given to the engine (onCropBox): frames rendered
  /// before the engine had it would put the old box back, so the box
  /// takes theirs only from this generation on. .max while the params
  /// are being worked out
  private var cropHeldUntil: UInt64 = 0
  /// the box was moved by keys: given to the engine once they stop
  private var nudgeCommit: DispatchWorkItem?
  /// the box was moved: crop's params should become it, as when
  /// darktable's crop GUI commits it on release (crop.c:1915-1935)
  var onCropBox: ((CGRect) -> Void)?
  /// the width over the height the box keeps, from crop's aspect, for an
  /// image of the given size; nil for freehand
  var cropRatio: ((CGSize) -> Double?)?

  /// the box can be drawn and dragged: the frame on top is of crop mode
  /// and turned as the canvas is (a frame from before a turn has its box
  /// the old way round)
  private var cropShown: Bool {
    guard cropping, cropBox != nil, cropBounds != nil, let top = detail ?? whole else { return false }
    return top.crop != nil && top.orientation == orientation
  }

  /// the engine has the box: frames of `generation` on show it. the frame
  /// on top already may
  func releaseCropHold(after generation: UInt64) {
    cropHeldUntil = generation
    if let top = detail ?? whole { takeCropBox(from: top) }
  }

  private func takeCropBox(from frame: UploadedFrame) {
    guard cropping, let crop = frame.crop else { return }
    cropBounds = crop.bounds
    cropPicture = Straighten.picture(crop.image)
    if let preview = cropPreview {
      cropBox = preview(crop)
      return setNeedsRedraw()
    }
    guard cropDrag == nil, frame.generation >= cropHeldUntil, cropBox != crop.box else { return }
    cropBox = crop.box
    setNeedsRedraw()
  }

  // MARK: the angle

  /// while the angle is dragged, the box for each frame of crop mode, in
  /// its coordinates: crop's params follow on release. the frame on top
  /// gets it at once
  var cropPreview: ((CropFrame) -> CGRect)? {
    didSet {
      guard cropPreview != nil, let top = detail ?? whole else { return }
      takeCropBox(from: top)
    }
  }

  /// the lines over the box while it is held (O steps through them)
  var cropGuide = CropGuide.thirds {
    didSet { if cropGuide != oldValue { setNeedsRedraw() } }
  }
  /// the guide shows a moment after it is chosen, so O shows what it chose
  private var guideShown = false
  private var guideHide: DispatchWorkItem?

  func flashGuide() {
    guideHide?.cancel()
    guideShown = true
    setNeedsRedraw()
    let hide = DispatchWorkItem { [weak self] in
      self?.guideShown = false
      self?.setNeedsRedraw()
    }
    guideHide = hide
    DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: hide)
  }

  /// the fine grid over the box, while the angle changes
  var straightenGrid = false {
    didSet { if straightenGrid != oldValue { setNeedsRedraw() } }
  }
  /// the straighten tool is chosen: the next drag draws its line, as
  /// Lightroom's tool's does, once
  var straightenArmed = false {
    didSet {
      guard straightenArmed != oldValue else { return }
      if straightenArmed { window?.makeFirstResponder(self) }
      window?.invalidateCursorRects(for: self)
    }
  }
  /// the straighten tool's line being drawn, in image pixels
  private var straightenLine: (from: CGPoint, to: CGPoint)?
  /// a line was drawn along a horizon or an upright, in image pixels, and
  /// the shortest line to take, 25 points as darktable's (ashift.c:4078)
  var onStraighten: ((CGPoint, CGPoint, Double) -> Void)?
  /// the tool was used, or put away
  var onStraightenDone: (() -> Void)?
  /// the angle a line drawn in image pixels would give, as Angle shows
  /// it; nil for a line shorter than the shortest taken
  var straightenAngle: ((CGPoint, CGPoint, Double) -> Double?)?

  /// the shortest line the tool takes, 25 points, in image pixels
  private func straightenShortest(_ z: CanvasZoom) -> Double { 25 * metalLayer.contentsScale / z.scale }

  /// the angle over the canvas, as the pane shows it: by a point in the
  /// image, or over the box's middle
  func showAngle(_ angle: Double, beside point: CGPoint? = nil) {
    let text = Self.angleFormat.format(angle) + "\u{00B0}"
    readout = (text, point.map { .beside($0) } ?? .center(cropBox ?? .zero))
  }
  private static let angleFormat = ValueFormat(fractionLength: 2)

  /// a press that draws the straighten tool's line: the tool chosen, or
  /// Command held in crop mode, as Lightroom's crop tool takes it
  private func beginStraighten(_ event: NSEvent) -> Bool {
    guard cropShown, let zoom, straightenArmed || event.modifierFlags.contains(.command) else { return false }
    let p = zoom.imagePoint(canvasPoint(event))
    straightenLine = (p, p)
    straightenGrid = true
    NSCursor.crosshair.push()
    return true
  }

  /// the line drawn from canvas points, as the mouse would: for test scripts
  func drawStraighten(from a: CGPoint, to b: CGPoint) {
    guard cropShown, let zoom else { return }
    straightenLine = (zoom.imagePoint(a), zoom.imagePoint(b))
    endStraighten()
  }

  private func endStraighten() {
    guard let line = straightenLine else { return }
    straightenLine = nil
    straightenGrid = false
    straightenArmed = false
    readout = nil
    setNeedsRedraw()
    onStraighten?(line.from, line.to, zoom.map(straightenShortest) ?? 0)
    onStraightenDone?()
  }

  /// how far from an edge a press takes it, in image pixels: 10 points
  /// outside, 20 inside, as Lightroom's handles reach about
  private func cropReach(_ z: CanvasZoom) -> CropBox.Reach {
    let point = metalLayer.contentsScale / z.scale
    return CropBox.Reach(outside: 10 * point, inside: 20 * point)
  }

  /// a press at a canvas point: false if it takes nothing of the box
  @discardableResult
  func beginCropDrag(at canvasPoint: CGPoint) -> Bool {
    guard cropShown, let zoom, let box = cropBox else { return false }
    let p = zoom.imagePoint(canvasPoint)
    guard let grab = CropBox.grab(at: p, box: box, reach: cropReach(zoom)) else { return false }
    nudgeCommit?.perform()
    cropDrag = (grab, box, p)
    if grab == .move { NSCursor.closedHand.push() }
    // the thirds show while the box is held, and its size
    showSize(of: box)
    setNeedsRedraw()
    return true
  }

  /// the pointer moved to a canvas point. Shift keeps a freehand box's
  /// shape and Option resizes it about its middle, as in Lightroom
  func moveCropDrag(to canvasPoint: CGPoint, shift: Bool = false, option: Bool = false) {
    guard cropDrag != nil else { return }
    cropPointer = (canvasPoint, shift, option)
    applyCropDrag()
    // held at the canvas's edge, zoomed in: the view scrolls on its own
    if let zoom, zoom.autoscroll(at: canvasPoint, point: metalLayer.contentsScale) != .zero, autoscrollAt == nil {
      autoscrollAt = CACurrentMediaTime()
      setNeedsRedraw()
    }
  }

  /// where the pointer is in a box drag, in canvas pixels, with Shift and
  /// Option: the drag follows it as the view scrolls under it
  private var cropPointer: (point: CGPoint, shift: Bool, option: Bool)?
  /// the view scrolls under a box drag held at the canvas's edge: since
  /// this display time
  private var autoscrollAt: CFTimeInterval?

  /// a refresh while autoscrolling: the view moves by the time since the
  /// last, and the box follows the pointer over the image moved under it
  private func autoscroll() {
    guard let at = autoscrollAt else { return }
    let now = CACurrentMediaTime()
    guard cropDrag != nil, let pointer = cropPointer, let zoom else {
      autoscrollAt = nil
      return
    }
    let v = zoom.autoscroll(at: pointer.point, point: metalLayer.contentsScale)
    guard v != .zero else {
      autoscrollAt = nil
      return
    }
    // a late refresh moves no further than two would have
    let dt = min(now - at, 1.0 / 30)
    autoscrollAt = now
    pan(by: CGVector(dx: v.dx * dt, dy: v.dy * dt))
    applyCropDrag()
    needsRedraw = true
  }

  private func applyCropDrag() {
    guard let drag = cropDrag, let zoom, let bounds = cropBounds, let (canvasPoint, shift, option) = cropPointer else { return }
    let p = zoom.imagePoint(canvasPoint)
    var ratio = cropRatio?(bounds.size)
    if ratio == nil, shift, drag.start.height > 0 { ratio = drag.start.width / drag.start.height }
    var box = CropBox.dragged(drag.grab, start: drag.start, by: CGVector(dx: p.x - drag.from.x, dy: p.y - drag.from.y),
                              bounds: bounds, ratio: ratio, aboutCenter: option)
    if let picture = cropPicture {
      box = CropBox.constrained(box, grab: drag.grab, start: drag.start, in: picture, ratio: ratio, aboutCenter: option)
    }
    guard box != cropBox else { return }
    cropBox = box
    showSize(of: box)
    setNeedsRedraw()
  }

  /// crop's ratio_d and ratio_n where they hold the box to a ratio; 0, 0
  /// for none: what the size readout aligns to, as the commit does
  var cropAligners: (() -> (d: Int, n: Int))?

  private func showSize(of box: CGRect) {
    let a = cropAligners?() ?? (d: 0, n: 0)
    readout = (CropBox.sizeText(CropBox.pixelSize(box, d: a.d, n: a.n)), .center(box))
  }

  // MARK: the readout

  /// where a readout sits: over the middle of a box in the image, kept on
  /// the canvas, as darktable places its size (crop.c:1666-1673); or by a
  /// point in the image, as Lightroom's angle follows its tool
  enum ReadoutPlace: Equatable {
    case center(CGRect)
    case beside(CGPoint)
  }

  /// what floats over the canvas while the box or the angle is dragged:
  /// the box's size, the angle. nil hides it
  var readout: (text: String, place: ReadoutPlace)? {
    didSet {
      if let readout { lastReadout = readout.text }
      placeReadout()
    }
  }
  /// for test scripts: the last text the readout showed
  private(set) var lastReadout: String?

  /// a layer over the Metal layer rather than text drawn by a shader:
  /// AppKit lays the text out, and only when it changes. made on its first
  /// show: made to be hidden as crop mode started, its font cost the
  /// first entry 3-4 ms
  private var readoutLayer: (pill: CALayer, text: CATextLayer) {
    if let made = readoutLayerMade { return made }
    let made = makeReadoutLayer()
    readoutLayerMade = made
    return made
  }
  private var readoutLayerMade: (pill: CALayer, text: CATextLayer)?

  private func makeReadoutLayer() -> (pill: CALayer, text: CATextLayer) {
    // no implicit animations: it jumps where it is put
    let still: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(),
                                      "hidden": NSNull(), "contents": NSNull()]
    let pill = CALayer()
    pill.actions = still
    pill.backgroundColor = CGColor(gray: 0, alpha: 0.6)
    pill.cornerRadius = 6
    pill.isHidden = true
    let text = CATextLayer()
    text.actions = still
    text.foregroundColor = CGColor(gray: 1, alpha: 0.95)
    text.font = Self.readoutFont
    text.fontSize = Self.readoutFont.pointSize
    text.alignmentMode = .center
    pill.addSublayer(text)
    metalLayer.addSublayer(pill)
    return (pill, text)
  }
  private static let readoutFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
  /// the readout's text size by its shape: its digits are all one width,
  /// so "6210 × 4140" is measured once for every size of four digits by
  /// four. measuring each drag event's text took 1-4 ms
  private var readoutSizes: [String: CGSize] = [:]

  private func readoutSize(_ text: String) -> CGSize {
    let shape = String(text.map { $0.isNumber ? "0" : $0 })
    if let size = readoutSizes[shape] { return size }
    let size = NSAttributedString(string: shape, attributes: [.font: Self.readoutFont]).size()
    readoutSizes[shape] = size
    return size
  }

  /// the text drawn last, and when: a drag changes it every event, and
  /// drawing it each time cost 1-8 ms on the main thread, so it is drawn
  /// at most 30 times a second, and once more when it stops changing
  private var readoutDrawnAt: CFTimeInterval = 0
  private var readoutRedraw: DispatchWorkItem?

  // no transaction of its own: one committed here flushed the layer tree,
  // text drawing included, inside the drag's event. the run loop's commits
  // it with the frame
  private func placeReadout() {
    guard let readout, let zoom = shownZoom else {
      readoutRedraw?.cancel()
      if let (pill, text) = readoutLayerMade, !pill.isHidden {
        pill.isHidden = true
        text.string = nil
      }
      return
    }
    let (pill, layer) = readoutLayer
    let scale = metalLayer.contentsScale
    let now = CACurrentMediaTime()
    if layer.string as? String != readout.text {
      readoutRedraw?.cancel()
      if now - readoutDrawnAt >= 1.0 / 30 || layer.string == nil {
        layer.string = readout.text
        readoutDrawnAt = now
        if layer.contentsScale != scale { layer.contentsScale = scale }
      } else {
        let redraw = DispatchWorkItem { [weak self] in self?.placeReadout() }
        readoutRedraw = redraw
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30, execute: redraw)
      }
    }
    let size = readoutSize(readout.text)
    let w = ceil(size.width) + 16, h = ceil(size.height) + 6
    // in points, from the canvas's top left
    var at: CGPoint
    switch readout.place {
    case let .center(box):
      let c = zoom.canvasPoint(CGPoint(x: box.midX, y: box.midY))
      at = CGPoint(x: c.x / scale - w / 2, y: c.y / scale - h / 2)
    case let .beside(p):
      let c = zoom.canvasPoint(p)
      at = CGPoint(x: c.x / scale + 16, y: c.y / scale + 16)
    }
    let margin = 8.0
    at.x = min(max(at.x, margin), bounds.width - w - margin)
    at.y = min(max(at.y, margin), bounds.height - h - margin)
    // the layer's y runs up unless AppKit flipped it with the view
    let y = metalLayer.isGeometryFlipped ? at.y : bounds.height - at.y - h
    pill.frame = CGRect(x: at.x, y: y, width: w, height: h)
    layer.frame = CGRect(x: 0, y: 3, width: w, height: h - 6)
    pill.isHidden = false
  }

  /// the press ended: the box goes to the engine if it moved
  func endCropDrag() {
    guard let drag = cropDrag else { return }
    cropDrag = nil
    cropPointer = nil
    autoscrollAt = nil
    readout = nil
    if drag.grab == .move { NSCursor.pop() }
    setNeedsRedraw()
    if let box = cropBox, box != drag.start { commitCrop(box) }
  }

  /// what was done to the box goes to the engine now: the photo is left
  func finishCrop() {
    endCropDrag()
    if let nudge = nudgeCommit, !nudge.isCancelled { nudge.perform() }
  }

  private func commitCrop(_ box: CGRect) {
    cropHeldUntil = .max
    onCropBox?(box)
  }

  /// the arrow keys: the box moves a point, ten with Shift, and goes to
  /// the engine when the keys stop
  private func nudgeCrop(_ event: NSEvent) -> Bool {
    let steps: [UInt16: CGVector] = [123: CGVector(dx: -1, dy: 0), 124: CGVector(dx: 1, dy: 0),
                                     125: CGVector(dx: 0, dy: 1), 126: CGVector(dx: 0, dy: -1)]
    guard let step = steps[event.keyCode] else { return false }
    guard cropShown, cropDrag == nil, let zoom, let box = cropBox, let bounds = cropBounds else { return true }
    let points = (event.modifierFlags.contains(.shift) ? 10 : 1) * metalLayer.contentsScale / zoom.scale
    var moved = CropBox.nudged(box, by: CGVector(dx: step.dx * points, dy: step.dy * points), bounds: bounds)
    if let picture = cropPicture { moved = CropBox.constrained(moved, grab: .move, start: box, in: picture) }
    guard moved != box else { return true }
    cropBox = moved
    cropHeldUntil = .max
    setNeedsRedraw()
    nudgeCommit?.cancel()
    let commit = DispatchWorkItem { [weak self] in
      guard let self, let box = cropBox else { return }
      nudgeCommit = nil
      commitCrop(box)
    }
    nudgeCommit = commit
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: commit)
    return true
  }

  /// the pointer's look over the box: a resize arrow on an edge or a
  /// corner, a hand inside
  private func cropCursor(at canvasPoint: CGPoint) -> NSCursor? {
    guard cropShown, let zoom, let box = cropBox else { return nil }
    guard let grab = CropBox.grab(at: zoom.imagePoint(canvasPoint), box: box, reach: cropReach(zoom)) else { return nil }
    let position: NSCursor.FrameResizePosition
    switch grab {
    case .move: return .openHand
    case [.left, .top]: position = .topLeft
    case [.right, .top]: position = .topRight
    case [.left, .bottom]: position = .bottomLeft
    case [.right, .bottom]: position = .bottomRight
    case .left: position = .left
    case .right: position = .right
    case .top: position = .top
    default: position = .bottom
    }
    return .frameResize(position: position, directions: .all)
  }

  private lazy var cropTracking: NSTrackingArea = {
    let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                              owner: self, userInfo: nil)
    addTrackingArea(area)
    return area
  }()

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    _ = cropTracking
    if let window, window.nextResponder !== leftoverKeys {
      leftoverKeys.nextResponder = window.nextResponder
      window.nextResponder = leftoverKeys
    }
  }

  override func mouseMoved(with event: NSEvent) {
    guard cropping, cropDrag == nil, straightenLine == nil else { return super.mouseMoved(with: event) }
    if straightenArmed || event.modifierFlags.contains(.command) { return NSCursor.crosshair.set() }
    (cropCursor(at: canvasPoint(event)) ?? (zoom?.fitting == false ? .openHand : .arrow)).set()
  }

  // Command shows the straighten tool's cursor as it is pressed
  override func flagsChanged(with event: NSEvent) {
    super.flagsChanged(with: event)
    guard cropping, cropDrag == nil, straightenLine == nil, let window else { return }
    let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
    guard bounds.contains(p) else { return }
    if straightenArmed || event.modifierFlags.contains(.command) { return NSCursor.crosshair.set() }
    let c = CGPoint(x: p.x * metalLayer.contentsScale, y: p.y * metalLayer.contentsScale)
    (cropCursor(at: c) ?? (zoom?.fitting == false ? .openHand : .arrow)).set()
  }

  override func cursorUpdate(with event: NSEvent) {
    guard cropping else { return super.cursorUpdate(with: event) }
    mouseMoved(with: event)
  }
  /// Return (true) or Esc in crop mode: Done or Cancel
  var onEndCrop: ((Bool) -> Void)?
  /// Lightroom's crop keys: O for the next overlay, X to turn the box
  enum CropKey { case nextGuide, swapOrientation }
  var onCropKey: ((CropKey) -> Void)?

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

  /// the arrow keys that nothing in the window took: true for a left or right
  /// one when the photo has the focus. it steps, or is at the list's end
  var onArrow: ((Int) -> Void)?
  private lazy var leftoverKeys = LeftoverKeys { [weak self] event in
    guard let self, [123, 124, 125, 126].contains(event.keyCode),
          event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) else { return false }
    if photoHasFocus, !picking, !cropping, event.keyCode <= 124 { onArrow?(event.keyCode == 123 ? -1 : 1) }
    // taken all the same: AppKit plays the alert sound for one that is not
    return true
  }

  /// nothing has the keyboard focus but the photo: or a button of the toolbar
  /// or the bar under the photo, which has no use for the arrow keys. with
  /// keyboard navigation on, a launch gives it to one
  private var photoHasFocus: Bool {
    guard let window, let view = window.firstResponder as? NSView, view !== self else { return true }
    if view is NSTableView { return false }
    let frame = view.convert(view.bounds, to: nil), canvas = convert(bounds, to: nil)
    return frame.midY > window.contentLayoutRect.maxY || (canvas.minX...canvas.maxX).contains(frame.midX)
  }

  /// the sidebar goes: the arrow keys step through the photos again, rather
  /// than its rows out of sight
  func takeFocusFromSidebar() {
    guard let window, let view = window.firstResponder as? NSView, view is NSTableView,
          view.convert(view.bounds, to: nil).midX < convert(bounds, to: nil).minX else { return }
    window.makeFirstResponder(nil)
  }

  /// whether keyDown has a use for a plain key now
  func takes(_ code: UInt16, _ chars: String) -> Bool {
    switch code {
    case 53: picking || cropping || interfaceHidden
    case 36, 76: picking || cropping
    case 123...126: cropping
    default: cropping && ["o", "x"].contains(chars.lowercased())
    }
  }

  override func keyDown(with event: NSEvent) {
    if straightenArmed, event.keyCode == 53 {
      // Esc puts the tool away before it cancels the crop
      straightenArmed = false
      onStraightenDone?()
    } else if picking, event.keyCode == 36 || event.keyCode == 76 {
      onPickWhole?()
    } else if picking, event.keyCode == 53 {
      onCancelPick?()
    } else if cropping, event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 53 {
      nudgeCommit?.perform()
      onEndCrop?(event.keyCode != 53)
    } else if cropping, event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let key = event.charactersIgnoringModifiers?.lowercased(), key == "o" || key == "x" {
      // Image > Crop Overlay > Next Overlay and Swap Crop Orientation take
      // these first; here when the menu's state has not caught up yet
      if key == "o" { onCropKey?(.nextGuide) } else { onCropKey?(.swapOrientation) }
    } else if cropping, nudgeCrop(event) {
      // the box moved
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

  /// the size in pixels the image should be rendered at, and the view in it
  var onPixelSize: ((CGSize, ZoomRequest?) -> Void)?
  /// the last size told of, and one not told yet
  private var toldSize = CGSize.zero
  private var newSize: CGSize?
  private var sizeRest: Task<Void, Never>?
  /// the canvas is being resized: its picture is scaled, and rendered again
  /// once that ends
  var isResizing: Bool { newSize != nil }
  /// the filmstrip's edge is held: the canvas may rest there, and go on
  var holdsSize = false {
    didSet { if !holdsSize, oldValue { restSize() } }
  }
  /// longer than a step of a panel's slide takes, on a busy machine too
  private static let sizeRests = Duration.milliseconds(100)

  private func resized(to size: CGSize) {
    guard size != newSize ?? toldSize else { return }
    // nothing to scale
    guard hasTexture else { return tell(size) }
    newSize = size
    restSize()
  }

  private func restSize() {
    sizeRest?.cancel()
    guard newSize != nil, !holdsSize, !inLiveResize else { return }
    sizeRest = Task { [weak self] in
      try? await Task.sleep(for: Self.sizeRests)
      guard !Task.isCancelled, let self, let size = newSize else { return }
      tell(size)
    }
  }

  private func tell(_ size: CGSize) {
    newSize = nil
    toldSize = size
    onPixelSize?(size, zoom?.request)
  }

  override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    restSize()
  }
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
    guard let f = top, let zoom else { return false }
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
    // compiling the shaders blocked the first draw 360-410 ms after an
    // update; on a worker it is done long before darktable's first frame
    let device = device
    pipelinesLoad = Task { [weak self] in
      let p: CanvasPipelines
      do {
        p = try await CanvasPipelines.load(device: device, pixelFormat: .rgba16Float)
      } catch {
        fatalError("canvas shaders: \(error)")
      }
      self?.pipelines = p
      if self?.zoom != nil { self?.setNeedsRedraw() }
      return p
    }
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
    resized(to: size)
    if var z = zoom, z.canvas != size {
      z.resize(canvas: size)
      update(z)
    }
    // a panel's slide ends in many steps of less than a pixel: drawn, they
    // left no drawable for the next that is one
    if size != drawnSize { draw(withLayout: true) }
  }

  // MARK: from one photo to the next

  /// the frames are the last photo's, until something of the next is there
  private var isNextPhoto = false
  /// how the next photo is turned, once known
  private var nextOrientation = Orientation.none
  private var isAdopting = false
  /// the preview under the first render, while that fades in: the camera's
  /// picture and darktable's differ in color and contrast
  private var fading: (preview: UploadedFrame, start: CFTimeInterval)?
  private static let fadeDuration = 0.15
  /// the preview, then the first render, was drawn
  var onFirstDraw: ((_ isPreview: Bool) -> Void)?
  private var drawnPreview = true, drawnRender = true

  /// another photo is to be shown, fitted. the last one stays on the canvas
  /// until show(preview:) or show(_:), as gray between them would flash
  func nextPhoto() {
    isNextPhoto = true
    nextOrientation = .none
    drawnPreview = false
    drawnRender = false
    fading = nil
    rawMask = nil
    picking = false
    pickedAreas = []
  }

  /// nothing of the next photo is there yet
  var isWaiting: Bool { isNextPhoto }

  /// the last photo goes, and nothing takes its place
  func clear() {
    nextPhoto()
    startNextPhoto()
    onZoomState?(ZoomState())
    setNeedsRedraw()
  }

  private func startNextPhoto() {
    guard isNextPhoto else { return }
    isNextPhoto = false
    transition = nil
    zoom = nil
    whole = nil
    detail = nil
    orientation = nextOrientation
  }

  /// the photo's edit is known, and turns it so: its preview is turned
  /// already, and the last photo stays as it is
  func adopt(_ to: Orientation) {
    if isNextPhoto { return nextOrientation = to }
    guard whole?.isPreview == true else { return orientation = to }
    whole!.orientation = to
    isAdopting = true
    orientation = to
    isAdopting = false
  }

  /// the photo until its first render comes
  func show(preview: UploadedFrame) {
    guard isNextPhoto || whole?.isPreview == true, detail == nil else { return }
    let to = isNextPhoto ? nextOrientation : orientation
    startNextPhoto()
    whole = preview
    whole!.orientation = to
    if var z = zoom {
      z.resize(image: preview.region.imageSize)
      update(z)
    } else {
      update(CanvasZoom(canvas: canvas, image: preview.region.imageSize))
    }
    draw()
  }

  /// some cameras' pictures are cut to another shape: such a one goes at once,
  /// as it would be stretched while it fades
  private func isSameShape(_ a: CGSize, _ turnA: Orientation, _ b: CGSize, _ turnB: Orientation) -> Bool {
    guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
    let x = turnA.swapsAxes ? a.height / a.width : a.width / a.height, y = turnB.swapsAxes ? b.height / b.width : b.width / b.height
    return abs(x / y - 1) < 0.01
  }

  func show(_ frame: UploadedFrame) {
    startNextPhoto()
    if let whole, whole.isPreview, detail == nil, frame.crop == nil,
       isSameShape(whole.region.imageSize, orientation.relative(to: whole.orientation), frame.region.imageSize,
                   orientation.relative(to: frame.orientation)) {
      fading = (whole, CACurrentMediaTime())
    }
    let previous = detail ?? whole
    framesShown += 1
    if !frame.region.isWhole { regionsShown += 1 }
    if frame.region.isWhole {
      whole = frame
      detail = nil
    } else {
      detail = frame
    }
    textureGeneration = frame.generation
    takeCropBox(from: frame)
    // the image's size is known from its first frame, and changes with a
    // crop. a frame rendered before a turn has the size from before it
    let size = frame.region.imageSize
    if size.width > 0, size.height > 0 {
      if var z = zoom {
        if let previous, (previous.crop == nil) != (frame.crop == nil),
           previous.orientation == orientation, frame.orientation == orientation {
          recrop(&z, image: size, from: previous.crop, to: frame.crop)
        } else if z.image != size, frame.orientation == orientation {
          z.resize(image: size)
          update(z)
        }
      } else {
        var z = CanvasZoom(canvas: canvas, image: size)
        z.turn(by: orientation.relative(to: frame.orientation))
        if frame.crop != nil { z.setInsets(cropInsets) }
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

  // MARK: crop mode's fit

  /// how tall crop mode's Done and Cancel prompt is over the canvas's
  /// bottom, in points: the image fits above it
  var cropPromptHeight: CGFloat = 60 {
    didSet {
      guard cropPromptHeight != oldValue, var z = zoom, (detail ?? whole)?.crop != nil else { return }
      z.setInsets(cropInsets)
      update(z)
    }
  }

  /// the room around the image at fit while it is shown uncropped, in
  /// device pixels: room for the handles across the box's line, and the
  /// prompt below, as Lightroom's crop tool shrinks the image
  private var cropInsets: CanvasZoom.Insets {
    let point = metalLayer.contentsScale
    let side = 24 * point
    return CanvasZoom.Insets(top: side, left: side, bottom: (cropPromptHeight + 12) * point, right: side)
  }

  /// an animation of the image's place on the canvas: drawn from `from`
  /// to the view, over `duration` seconds from `start`
  private var transition: (from: CanvasZoom, start: CFTimeInterval)?
  private static let transitionDuration = 0.25

  /// the view as drawn now: the view itself, or a frame of the animation
  /// to it
  private var shownZoom: CanvasZoom? {
    guard let zoom, let t = transition else { return zoom }
    let p = min(max((CACurrentMediaTime() - t.start) / Self.transitionDuration, 0), 1)
    // eased out, as the window's own animations are
    return zoom.moving(from: t.from, 1 - pow(1 - p, 3))
  }

  private var transitioning: Bool {
    guard let t = transition else { return false }
    return CACurrentMediaTime() - t.start < Self.transitionDuration
  }

  /// crop mode's frames arrived, or the cropped image's after it: the
  /// image becomes the uncropped one (or back), shifted by where the box
  /// lies in it, and fits with the room crop mode keeps (or without). it
  /// moves there from where it was drawn, so the box's part of the
  /// picture never jumps
  private func recrop(_ z: inout CanvasZoom, image size: CGSize, from old: CropFrame?, to new: CropFrame?) {
    let shift = new.map { CGVector(dx: $0.box.minX, dy: $0.box.minY) }
      ?? old.map { CGVector(dx: -$0.box.minX, dy: -$0.box.minY) } ?? .zero
    let drawn = shownZoom ?? z
    z.recrop(image: size, shift: shift, insets: new != nil ? cropInsets : .zero)
    let start = z.showing(scale: drawn.scale, origin: CGPoint(x: drawn.origin.x - shift.dx * drawn.scale,
                                                              y: drawn.origin.y - shift.dy * drawn.scale))
    update(z)
    transition = (start, CACurrentMediaTime())
    setNeedsRedraw()
  }

  /// for test scripts: the view as drawn, and whether it is still moving
  var drawnZoom: CanvasZoom? { shownZoom }
  var animating: Bool { transitioning || fading != nil }

  // MARK: zooming

  /// change the view: drawn at the next display refresh, and asked of the
  /// engine
  private func update(_ z: CanvasZoom) {
    let old = zoom
    zoom = z
    guard z != old else { return }
    if old?.request != z.request, !isResizing { onZoom?(z.request) }
    if old?.fitting != z.fitting { window?.invalidateCursorRects(for: self) }
    onZoomState?(ZoomState(z))
    setNeedsRedraw()
  }

  private func change(_ body: (inout CanvasZoom) -> Void) {
    guard var z = zoom else { return }
    // a gesture takes the view from wherever the animation is
    if transition != nil {
      transition = nil
      setNeedsRedraw()
    }
    body(&z)
    update(z)
  }

  func zoomIn() { change { $0.zoomIn() } }
  func zoomOut() { change { $0.zoomOut() } }
  func zoomToFit() { change { $0.fit() } }
  func actualSize() { change { $0.actualSize() } }
  func zoom(toStop stop: Double) { change { $0.zoom(toStop: stop) } }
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
    // a press lands where the image is meant to be, not on the animation
    if transition != nil {
      transition = nil
      setNeedsRedraw()
    }
    if picking, let zoom {
      pickFrom = zoom.imagePoint(canvasPoint(event))
      pickTo = pickFrom
      return
    }
    if cropping, beginStraighten(event) { return }
    if cropping, beginCropDrag(at: canvasPoint(event)) { return }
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
    if let line = straightenLine, let zoom {
      let to = zoom.imagePoint(canvasPoint(event))
      straightenLine = (line.from, to)
      // the angle the line would give, by the pointer, as Lightroom's
      // tool shows it; nothing for a line too short to take
      if let angle = straightenAngle?(line.from, to, straightenShortest(zoom)) {
        showAngle(angle, beside: to)
      } else {
        readout = nil
      }
      setNeedsRedraw()
      return
    }
    if cropDrag != nil {
      let flags = event.modifierFlags
      moveCropDrag(to: canvasPoint(event), shift: flags.contains(.shift), option: flags.contains(.option))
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
    if straightenLine != nil {
      NSCursor.pop()
      return endStraighten()
    }
    if cropDrag != nil { return endCropDrag() }
    if dragFrom != nil, zoom?.fitting == false { NSCursor.pop() }
    dragFrom = nil
  }

  override func resetCursorRects() {
    // the box's cursor follows the pointer (cursorUpdate)
    if cropping, straightenArmed { return addCursorRect(bounds, cursor: .crosshair) }
    if cropping { return }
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
    guard needsRedraw || transition != nil || fading != nil || autoscrollAt != nil else {
      link.isPaused = true
      return
    }
    needsRedraw = false
    autoscroll()
    // the animation's last frame lands where the view is, then it ends
    if transition != nil, !transitioning {
      transition = nil
    }
    if let fading, CACurrentMediaTime() - fading.start >= Self.fadeDuration { self.fading = nil }
    draw()
  }

  /// where a rectangle of the image lies on the canvas, in clip space
  private func clipRect(_ imageRect: CGRect, _ z: CanvasZoom) -> SIMD4<Float> {
    canvasClipRect(z.canvasRect(imageRect))
  }

  /// the areas picked before, dashed, and the one being drawn. a point
  /// wide each way, light inside dark
  private func drawPickAreas(_ enc: MTLRenderCommandEncoder, _ z: CanvasZoom, _ p: CanvasPipelines) {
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
    enc.setRenderPipelineState(p.outline)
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

  /// crop mode's box over the uncropped image (CropOverlay)
  private func drawCropBox(_ enc: MTLRenderCommandEncoder, _ z: CanvasZoom, _ p: CanvasPipelines) {
    guard cropShown, let box = cropBox, let bounds = cropBounds else { return }
    let elements = CropOverlay.elements(box: z.canvasRect(box), bounds: z.canvasRect(bounds),
                                        point: metalLayer.contentsScale, dragging: cropDrag != nil || guideShown,
                                        fine: straightenGrid, guide: cropGuide)
    enc.setRenderPipelineState(p.rect)
    for var e in elements {
      var clip = canvasClipRect(e.quad)
      enc.setVertexBytes(&clip, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
      enc.setFragmentBytes(&e, length: MemoryLayout<CropOverlay.Element>.stride, index: 0)
      enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
    guard let line = straightenLine else { return }
    enc.setRenderPipelineState(p.line)
    for var l in CropOverlay.straightenLine(from: z.canvasPoint(line.from), to: z.canvasPoint(line.to),
                                            point: metalLayer.contentsScale) {
      var clip = canvasClipRect(l.quad)
      enc.setVertexBytes(&clip, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
      enc.setFragmentBytes(&l, length: MemoryLayout<CropOverlay.Line>.stride, index: 0)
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
  /// counted down where it is told: the main thread, busy with a panel's
  /// slide, came to it so late that steps went undrawn
  private let drawablesOut = DrawablesOut()
  /// the canvas as it was drawn last
  private var drawnSize = CGSize.zero

  /// for test scripts: how often a new size waited for a refresh, the last
  /// picture stretched to it meanwhile
  private(set) var layoutsUndrawn = 0

  /// `withLayout`: shown in the same frame as the layer's new size, as the
  /// last picture stretched to that size otherwise shows for a frame
  private func draw(withLayout: Bool = false) {
    // drawn again when they are ready
    guard let pipelines else { return }
    // no drawable to spare: draw at the next refresh instead of waiting
    guard drawablesOut.count < metalLayer.maximumDrawableCount - 1 else {
      if withLayout { layoutsUndrawn += 1 }
      setNeedsRedraw()
      return
    }
    if metalLayer.presentsWithTransaction != withLayout { metalLayer.presentsWithTransaction = withLayout }
    let t0 = ContinuousClock.now
    let d = metalLayer.nextDrawable()
    Self.worstDrawableWait = max(Self.worstDrawableWait, .now - t0)
    guard let drawable = d,
          let cmd = queue.makeCommandBuffer() else { return }
    recordPlacement(drawable.texture)
    encode(cmd, into: drawable.texture, pipelines)
    let generation = textureGeneration
    cmd.addScheduledHandler { [weak self] _ in
      DispatchQueue.main.async { self?.onPresented?(generation) }
    }
    drawnSize = CGSize(width: drawable.texture.width, height: drawable.texture.height)
    drawablesOut.add(1)
    drawable.addPresentedHandler { [drawablesOut] _ in drawablesOut.add(-1) }
    if withLayout {
      cmd.commit()
      cmd.waitUntilScheduled()
      drawable.present()
      needsRedraw = false
    } else {
      cmd.present(drawable)
      cmd.commit()
    }
    guard !isNextPhoto, let top = detail ?? whole, !(top.isPreview ? drawnPreview : drawnRender) else { return }
    if top.isPreview { drawnPreview = true } else { drawnRender = true }
    onFirstDraw?(top.isPreview)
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
    guard let pipelines = await pipelinesLoad?.value, let texture = device.makeTexture(descriptor: d),
          let cmd = queue.makeCommandBuffer() else { return nil }
    encode(cmd, into: texture, pipelines)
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
    // the readout floats over the canvas in a layer of its own
    if let pill = readoutLayerMade?.pill, !pill.isHidden {
      let scale = metalLayer.contentsScale
      let f = pill.frame
      let top = metalLayer.isGeometryFlipped ? f.minY : bounds.height - f.maxY
      ctx.saveGState()
      ctx.translateBy(x: f.minX * scale, y: CGFloat(h) - (top + f.height) * scale)
      ctx.scaleBy(x: scale, y: scale)
      // on screen the flip comes from the Metal layer, which render(in:)
      // does not draw through
      if metalLayer.isGeometryFlipped {
        ctx.translateBy(x: 0, y: f.height)
        ctx.scaleBy(x: 1, y: -1)
      }
      pill.render(in: ctx)
      ctx.restoreGState()
    }
    return ctx.makeImage()
  }

  /// for test scripts: where each drawing put what it showed
  struct Placement {
    struct Shown {
      /// "preview", "draft" or "full"
      let source: String
      /// the whole photo's, from the window's top left in pixels, as this
      /// frame has it
      let rect: CGRect
      let texture: CGSize
      let region: FrameRegion
    }
    let at: ContinuousClock.Instant
    let photo: Int?
    /// the last of them lies over the first
    let frames: [Shown]
    /// how much of it shows
    let fade: Double
    /// the canvas in the window, and its drawable's size
    let canvas: CGRect
    let drawable: CGSize
    /// nothing of the next photo is there yet: the last one, still
    let isWaiting: Bool
  }
  /// noted while not nil, up to a number of them
  var placements: [Placement]?

  /// the frames drawn, the lower first, and how much the upper one shows
  private var layers: (under: UploadedFrame?, over: UploadedFrame?, fade: Double) {
    let fade = fading.map { min(max((CACurrentMediaTime() - $0.start) / Self.fadeDuration, 0), 1) } ?? 1
    return (fading?.preview ?? whole, fading == nil ? detail : detail ?? whole, fade)
  }

  private func recordPlacement(_ drawable: MTLTexture) {
    guard let noted = placements, noted.count < 2000, let zoom = shownZoom else { return }
    let scale = metalLayer.contentsScale, frame = convert(bounds, to: nil), layers = layers
    let canvas = CGRect(x: frame.minX * scale, y: ((window?.contentView?.bounds.height ?? 0) - frame.maxY) * scale,
                        width: frame.width * scale, height: frame.height * scale)
    let frames = [layers.under, layers.over].compactMap { $0 }.map { f in
      // of the whole photo, for a frame of a part of it too
      let image = f.region.imageSize
      var whole = f.canvasFrame
      whole.region = FrameRegion(x: 0, y: 0, width: Int(image.width), height: Int(image.height), scale: 1,
                                 imageWidth: Int(image.width), imageHeight: Int(image.height))
      let rect = CanvasLayout.placement(whole, shown: orientation, zoom).rect
      return Placement.Shown(source: f.isPreview ? "preview" : f.region.scale >= zoom.scale * 0.99 ? "full" : "draft",
                             rect: rect.offsetBy(dx: canvas.minX, dy: canvas.minY),
                             texture: CGSize(width: f.texture.width, height: f.texture.height), region: f.region)
    }
    placements!.append(Placement(at: .now, photo: photo?(), frames: frames, fade: layers.fade, canvas: canvas,
                                 drawable: CGSize(width: drawable.width, height: drawable.height), isWaiting: isNextPhoto))
  }
  /// the photo in the window, for the above
  var photo: (() -> Int?)?

  /// what the canvas shows, drawn into `target`
  private func encode(_ cmd: MTLCommandBuffer, into target: MTLTexture, _ p: CanvasPipelines) {
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    let gray = Double(background.linear)
    pass.colorAttachments[0].clearColor = MTLClearColor(red: gray, green: gray, blue: gray, alpha: 1)
    pass.colorAttachments[0].storeAction = .store
    let enc = cmd.makeRenderCommandEncoder(descriptor: pass)!
    if let zoom = shownZoom {
      let (under, over, fade) = layers
      p.image.draw(enc, canvas: canvas, zoom: zoom, orientation: orientation,
                   whole: under?.canvasFrame, detail: over?.canvasFrame, fade: fade,
                   overlay: CanvasOverlay(marking: markedClipping), backdrop: background.rgba)
      // a mask is of the frame on top's geometry, so it turns with it
      if showRawClipping, let mask = rawMask, let top, mask.geometry == top.geometry {
        let turn = orientation.relative(to: top.orientation)
        let size = turn.swapsAxes ? CGSize(width: mask.size.height, height: mask.size.width) : mask.size
        if size == zoom.image {
          enc.setRenderPipelineState(p.raw)
          var rect = clipRect(CGRect(origin: .zero, size: size), zoom)
          var bits = UInt32(turn.rawValue)
          enc.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
          enc.setVertexBytes(&bits, length: MemoryLayout<UInt32>.size, index: 1)
          enc.setFragmentTexture(mask.texture, index: 0)
          enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
      }
      drawCropBox(enc, zoom, p)
      drawPickAreas(enc, zoom, p)
    }
    enc.endEncoding()
  }
}

/// drawables given to the display and not on it yet
private final class DrawablesOut: Sendable {
  private let out = Mutex(0)
  var count: Int { out.withLock { $0 } }
  func add(_ n: Int) { out.withLock { $0 += n } }
}

/// after the window in the responder chain: gets the keys nothing took. the
/// canvas itself takes the focus only in crop mode and the like: a view that
/// had it all along would lose it to every field and slider
final class LeftoverKeys: NSResponder {
  private let take: (NSEvent) -> Bool

  init(_ take: @escaping (NSEvent) -> Bool) {
    self.take = take
    super.init()
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override func keyDown(with event: NSEvent) { if !take(event) { super.keyDown(with: event) } }
}

struct ImageView: NSViewRepresentable {
  let model: EditorModel
  var markedClipping: ClippingEnds = []
  var showRawClipping = false
  var background = CanvasBackground.standard

  func makeNSView(context: Context) -> MetalImageView {
    let view = MetalImageView(frame: .zero)
    model.attach(view)
    return view
  }

  func updateNSView(_ nsView: MetalImageView, context: Context) {
    nsView.markedClipping = markedClipping
    nsView.showRawClipping = showRawClipping
    nsView.background = background
    model.showRawClipping(showRawClipping)
  }
}
