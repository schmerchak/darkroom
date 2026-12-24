import CoreGraphics
import Metal

/// a frame as the canvas draws it: its pixels, the part of the image they
/// cover, and how its pass turned the image
public struct CanvasFrame {
  public var texture: MTLTexture
  public var region: FrameRegion
  public var orientation: Orientation
  /// mipmap levels the canvas may read: 1 until they have been made
  public var levels: Int
  /// stands for the photo until its render: how large that is in full is not
  /// known yet, so it goes wherever the photo is
  public var fillsImage: Bool

  public init(texture: MTLTexture, region: FrameRegion, orientation: Orientation, levels: Int = 1, fillsImage: Bool = false) {
    self.texture = texture
    self.region = region
    self.orientation = orientation
    self.levels = levels
    self.fillsImage = fillsImage
  }
}

/// where the image and its frames lie on the canvas, in device pixels
/// (pixel k spans k to k + 1)
public enum CanvasLayout {
  /// the image's outline: from its full size and the view alone, so that
  /// its edges stay put whichever frame fills it. a frame's own pixels end
  /// at its rounded size, a draft's 4 image pixels apart
  public static func outline(_ z: CanvasZoom) -> CGRect {
    z.canvasRect(CGRect(origin: .zero, size: z.image))
  }

  /// a rectangle of a canvas of `canvas` pixels in clip space, as its left
  /// top and its right bottom
  public static func clip(_ r: CGRect, canvas: CGSize) -> SIMD4<Float> {
    let w = canvas.width, h = canvas.height
    return SIMD4(Float(r.minX / w * 2 - 1), Float(1 - r.minY / h * 2),
                 Float(r.maxX / w * 2 - 1), Float(1 - r.maxY / h * 2))
  }

  public static func placement(_ f: CanvasFrame, shown: Orientation, _ z: CanvasZoom) -> (rect: CGRect, turn: Orientation) {
    guard !f.fillsImage else { return (outline(z), shown.relative(to: f.orientation)) }
    return placement(f.region, rendered: f.orientation, shown: shown, z)
  }

  /// where a frame lies on the canvas, and how it is turned there: by the
  /// turn since it was rendered
  public static func placement(_ region: FrameRegion, rendered: Orientation, shown: Orientation,
                               _ z: CanvasZoom) -> (rect: CGRect, turn: Orientation) {
    let turn = shown.relative(to: rendered)
    guard turn != .none else { return (z.canvasRect(region.imageRect), .none) }
    let size = region.imageSize, r = region.imageRect
    let fraction = turn.map(CGRect(x: r.minX / size.width, y: r.minY / size.height,
                                   width: r.width / size.width, height: r.height / size.height))
    let turned = CGRect(x: fraction.minX * z.image.width, y: fraction.minY * z.image.height,
                        width: fraction.width * z.image.width, height: fraction.height * z.image.height)
    return (z.canvasRect(turned), turn)
  }

  /// the map from a canvas point to the frame's texel coordinates (texel i
  /// spans i to i + 1), for a frame of `size` texels drawn over `rect`
  /// turned by `turn`, as `FrameMap` in CanvasShader.source holds it
  public static func map(rect: CGRect, turn: Orientation, size: CGSize) -> CanvasFrameMap {
    // a canvas point's fraction across the rect, then the fraction of the
    // frame it shows (Orientation.unmap), then texels
    func unit(_ p: CGPoint) -> CGPoint {
      let f = turn.unmap(CGPoint(x: (p.x - rect.minX) / rect.width, y: (p.y - rect.minY) / rect.height))
      return CGPoint(x: f.x * size.width, y: f.y * size.height)
    }
    // affine: its value at the origin and its change along x and y
    let o = unit(.zero), ex = unit(CGPoint(x: 1, y: 0)), ey = unit(CGPoint(x: 0, y: 1))
    let rowX = SIMD4<Float>(Float(ex.x - o.x), Float(ey.x - o.x), Float(o.x), Float(size.width))
    let rowY = SIMD4<Float>(Float(ex.y - o.y), Float(ey.y - o.y), Float(o.y), Float(size.height))
    // texels per canvas pixel: the scale is the same both ways
    let k = (Double(abs(rowX.x) + abs(rowX.y)) * Double(abs(rowY.x) + abs(rowY.y))).squareRoot()
    return CanvasFrameMap(rowX: rowX, rowY: rowY, texelsPerPixel: Float(k))
  }
}

/// `FrameMap` in CanvasShader.source
public struct CanvasFrameMap: Sendable {
  /// texel x = rowX.x * canvas x + rowX.y * canvas y + rowX.z; w the width
  public var rowX = SIMD4<Float>.zero
  /// likewise for texel y; w the height
  public var rowY = SIMD4<Float>.zero
  /// texels across a canvas pixel: over 1, the frame is drawn smaller
  public var texelsPerPixel: Float = 1
  public var present: UInt32 = 0
  /// mipmap levels made, which the shader may read
  public var levels: UInt32 = 1
  private var pad: UInt32 = 0

  public init() {}

  public init(rowX: SIMD4<Float>, rowY: SIMD4<Float>, texelsPerPixel: Float) {
    self.rowX = rowX
    self.rowY = rowY
    self.texelsPerPixel = texelsPerPixel
    present = 1
  }
}

/// `CanvasImage` in CanvasShader.source
public struct CanvasImageUniforms: Sendable {
  /// left, top, right, bottom in canvas pixels
  public var outline = SIMD4<Float>.zero
  public var backdrop = SIMD4<Float>.zero
  public var whole = CanvasFrameMap()
  public var detail = CanvasFrameMap()
  /// x: how much of the detail frame shows, over the whole one
  public var fade = SIMD4<Float>(repeating: 1)

  public init() {}
}

/// draws the image on the canvas: its frames inside its outline, the
/// outline's partly covered pixels blended with the backdrop
public final class CanvasImageRenderer {
  public let pipeline: MTLRenderPipelineState

  public convenience init(device: MTLDevice, pixelFormat: MTLPixelFormat) throws {
    try self.init(device: device, library: device.makeLibrary(source: CanvasShader.source, options: nil),
                  pixelFormat: pixelFormat)
  }

  /// from CanvasShader.source compiled into `lib`
  public init(device: MTLDevice, library lib: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = lib.makeFunction(name: "vmain")
    d.fragmentFunction = lib.makeFunction(name: "fimage")
    d.colorAttachments[0].pixelFormat = pixelFormat
    pipeline = try device.makeRenderPipelineState(descriptor: d)
  }

  /// the uniforms for a view: `whole` under `detail`, the image shown at
  /// `orientation`
  public func uniforms(zoom z: CanvasZoom, orientation: Orientation, whole: CanvasFrame?, detail: CanvasFrame?,
                       backdrop: SIMD4<Float>) -> CanvasImageUniforms {
    var u = CanvasImageUniforms()
    let o = CanvasLayout.outline(z)
    u.outline = SIMD4(Float(o.minX), Float(o.minY), Float(o.maxX), Float(o.maxY))
    u.backdrop = backdrop
    func map(_ f: CanvasFrame) -> CanvasFrameMap {
      let (rect, turn) = CanvasLayout.placement(f, shown: orientation, z)
      var m = CanvasLayout.map(rect: rect, turn: turn,
                               size: CGSize(width: f.texture.width, height: f.texture.height))
      m.levels = UInt32(max(1, min(f.levels, f.texture.mipmapLevelCount)))
      return m
    }
    if let whole { u.whole = map(whole) }
    if let detail { u.detail = map(detail) }
    return u
  }

  /// draws into a pass on a canvas of `canvas` pixels
  public func draw(_ enc: MTLRenderCommandEncoder, canvas: CGSize, zoom z: CanvasZoom, orientation: Orientation,
                   whole: CanvasFrame?, detail: CanvasFrame?, fade: Double = 1, overlay: CanvasOverlay,
                   backdrop: SIMD4<Float>) {
    guard let any = whole ?? detail else { return }
    var u = uniforms(zoom: z, orientation: orientation, whole: whole, detail: detail, backdrop: backdrop)
    u.fade.x = Float(fade)
    var overlay = overlay
    // a pixel past the outline each way, for the partly covered ones
    var clip = CanvasLayout.clip(CanvasLayout.outline(z).insetBy(dx: -1, dy: -1), canvas: canvas)
    enc.setRenderPipelineState(pipeline)
    enc.setVertexBytes(&clip, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
    enc.setFragmentBytes(&overlay, length: MemoryLayout<CanvasOverlay>.size, index: 0)
    enc.setFragmentBytes(&u, length: MemoryLayout<CanvasImageUniforms>.size, index: 1)
    enc.setFragmentTexture((whole ?? any).texture, index: 0)
    enc.setFragmentTexture((detail ?? any).texture, index: 1)
    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
  }
}
