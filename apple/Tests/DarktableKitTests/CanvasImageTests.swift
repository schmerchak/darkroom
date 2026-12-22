import CoreGraphics
import Metal
import simd
import Testing
@testable import DarktableKit

/// draws frames through the canvas's image shader into a float target
struct CanvasDraw {
  let device: MTLDevice
  let renderer: CanvasImageRenderer
  let queue: MTLCommandQueue

  init() throws {
    device = try #require(MTLCreateSystemDefaultDevice())
    renderer = try CanvasImageRenderer(device: device, pixelFormat: .rgba32Float)
    queue = try #require(device.makeCommandQueue())
  }

  /// a texture of `width` x `height` pixels, with its mipmaps when asked
  func texture(_ pixels: [SIMD4<Float>], width: Int, height: Int, mipmaps: Bool = false) throws -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width, height: height,
                                                     mipmapped: mipmaps)
    d.storageMode = .shared
    let tex = try #require(device.makeTexture(descriptor: d))
    tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels,
                bytesPerRow: width * 16)
    if mipmaps, let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() {
      blit.generateMipmaps(for: tex)
      blit.endEncoding()
      cmd.commit()
      cmd.waitUntilCompleted()
    }
    return tex
  }

  func draw(_ z: CanvasZoom, orientation: Orientation = .none, whole: CanvasFrame?, detail: CanvasFrame? = nil,
            clipping: Bool = false, backdrop: SIMD4<Float> = [0, 0, 0, 1]) throws -> [SIMD4<Float>] {
    let w = Int(z.canvas.width), h = Int(z.canvas.height)
    let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
    td.storageMode = .shared
    td.usage = [.renderTarget]
    let target = try #require(device.makeTexture(descriptor: td))
    let cmd = try #require(queue.makeCommandBuffer())
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(backdrop.x), green: Double(backdrop.y),
                                                        blue: Double(backdrop.z), alpha: 1)
    pass.colorAttachments[0].storeAction = .store
    let enc = try #require(cmd.makeRenderCommandEncoder(descriptor: pass))
    renderer.draw(enc, canvas: z.canvas, zoom: z, orientation: orientation, whole: whole, detail: detail,
                  overlay: CanvasOverlay(clipping: clipping), backdrop: backdrop)
    enc.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()
    var out = [SIMD4<Float>](repeating: .zero, count: w * h)
    target.getBytes(&out, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    return out
  }
}

struct CanvasImageTests {
  /// a whole-image frame as the engine renders it at `scale`: the scaled
  /// size rounded down, its first pixel the sample at the center of the
  /// image's (dte_frame_origin)
  private func frame(_ draw: CanvasDraw, image: CGSize, scale: Double, rendered: Orientation = .none) throws
    -> CanvasFrame
  {
    let w = Int(image.width * scale), h = Int(image.height * scale)
    let region = FrameRegion(x: 0, y: 0, width: w, height: h, scale: scale, imageWidth: Int(image.width),
                             imageHeight: Int(image.height), left: 0.5 - 0.5 / scale, top: 0.5 - 0.5 / scale)
    let tex = try draw.texture([SIMD4<Float>](repeating: [1, 1, 1, 1], count: w * h), width: w, height: h)
    return CanvasFrame(texture: tex, region: region, orientation: rendered)
  }

  /// where the image's edges lie in a drawing of a white image on black:
  /// the covered share of each row's and column's pixels, summed
  private func edges(_ px: [SIMD4<Float>], _ size: CGSize, inside o: CGRect)
    -> (left: Double, top: Double, right: Double, bottom: Double)
  {
    let w = Int(size.width), h = Int(size.height)
    let shown = o.intersection(CGRect(origin: .zero, size: size))
    let row = Int(shown.midY), col = Int(shown.midX)
    var across = 0.0, down = 0.0, left = 0.0, top = 0.0
    for x in 0..<w { across += Double(px[row * w + x].x) }
    for y in 0..<h { down += Double(px[y * w + col].x) }
    // the first pixel with any of the image, less what of it is uncovered
    if let x = (0..<w).first(where: { px[row * w + $0].x > 1e-4 }) { left = Double(x) + 1 - Double(px[row * w + x].x) }
    if let y = (0..<h).first(where: { px[$0 * w + col].x > 1e-4 }) { top = Double(y) + 1 - Double(px[y * w + col].x) }
    return (left, top, left + across, top + down)
  }

  /// the image's edges lie where its outline does, and stay put when the
  /// frame filling it changes from a draft at a quarter of the scale to
  /// the full frame, which end at different rounded sizes: fitted, zoomed
  /// in and panned to a corner, and turned since the draft was rendered
  @Test(arguments: [false, true])
  func edgesStayPutFromDraftToFullFrame(turned: Bool) throws {
    let draw = try CanvasDraw()
    let image = CGSize(width: 391, height: 263)
    let canvas = CGSize(width: 160, height: 100)
    let shown: Orientation = turned ? .clockwise : .none
    var zooms: [CanvasZoom] = []
    var z = CanvasZoom(canvas: canvas, image: image)
    if turned { z.turn(by: .clockwise) }
    zooms.append(z)
    z.zoom(to: 0.613, about: CGPoint(x: 80, y: 50))
    z.pan(by: CGVector(dx: 1000, dy: 1000))
    zooms.append(z)
    z.pan(by: CGVector(dx: -3000, dy: -3000))
    zooms.append(z)
    for z in zooms {
      let o = CanvasLayout.outline(z)
      let full = try draw.draw(z, orientation: shown, whole: frame(draw, image: z.image, scale: z.scale, rendered: shown))
      // the draft was rendered before the turn
      let draft = try draw.draw(z, orientation: shown, whole: frame(draw, image: image, scale: z.scale / 4))
      let a = edges(draft, canvas, inside: o), b = edges(full, canvas, inside: o)
      // where an edge is off the canvas, the canvas's edge
      let expected = (left: max(o.minX, 0), top: max(o.minY, 0), right: min(o.maxX, canvas.width),
                      bottom: min(o.maxY, canvas.height))
      for (name, d, f, e) in [("left", a.left, b.left, expected.left), ("top", a.top, b.top, expected.top),
                              ("right", a.right, b.right, expected.right),
                              ("bottom", a.bottom, b.bottom, expected.bottom)] {
        #expect(abs(d - f) < 0.01, "\(name) at scale \(z.scale): draft \(d), full \(f)")
        #expect(abs(f - e) < 0.01, "\(name) at scale \(z.scale): \(f), outline \(e)")
      }
    }
  }

  /// a frame drawn at its own size, on whole pixels, shows its pixels as
  /// they are
  @Test func aFrameAtItsOwnSizeIsUnchanged() throws {
    let draw = try CanvasDraw()
    let w = 12, h = 7
    let pixels = (0..<(w * h)).map { i in SIMD4<Float>(Float(i % 5) / 4, Float(i % 3) / 2, Float(i) / 84, 1) }
    let tex = try draw.texture(pixels, width: w, height: h)
    let size = CGSize(width: w, height: h)
    let z = CanvasZoom(canvas: size, image: size)
    let region = FrameRegion(x: 0, y: 0, width: w, height: h, scale: 1, imageWidth: w, imageHeight: h)
    let out = try draw.draw(z, whole: CanvasFrame(texture: tex, region: region, orientation: .none))
    for i in 0..<(w * h) {
      // the target is half floats
      #expect(simd_reduce_max(abs(out[i] - pixels[i])) < 1e-3, "pixel \(i): \(out[i]) vs \(pixels[i])")
    }
  }
}
