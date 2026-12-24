import CoreGraphics
import Metal
import Testing
@testable import DarktableKit

/// crop mode's overlay: the dimmed outside, outline, handles and thirds
struct CropOverlayTests {
  let bounds = CGRect(x: 10.25, y: 8.5, width: 600, height: 400)
  let box = CGRect(x: 110.4, y: 60.7, width: 300.3, height: 200.2)

  @Test func dimsTheImageOutsideTheBoxOnly() {
    let dim = CropOverlay.elements(box: box, bounds: bounds, point: 2, dragging: false)[0]
    #expect(dim.color == CropOverlay.dim)
    // inside the box: nothing; outside it, on the image: the dim;
    // past the image: nothing
    #expect(CropOverlay.shade(dim, x: 200, y: 150).w == 0)
    #expect(abs(CropOverlay.shade(dim, x: 50, y: 150).w - CropOverlay.dim.w) < 1e-6)
    #expect(CropOverlay.shade(dim, x: 5, y: 150).w == 0)
    // the box's left edge at 110.4: the pixel from 110 to 111 is 40% outside
    #expect(abs(CropOverlay.shade(dim, x: 110, y: 150).w - CropOverlay.dim.w * 0.4) < 1e-5)
  }

  @Test func thirdsOnlyWhileDragging() {
    let still = CropOverlay.elements(box: box, bounds: bounds, point: 2, dragging: false)
    let dragged = CropOverlay.elements(box: box, bounds: bounds, point: 2, dragging: true)
    #expect(dragged.count == still.count + 4)
  }

  /// across the box's line, half in and half out, as Lightroom's
  @Test func handlesSitOnTheBoxsLineAtItsCornersAndEdges() {
    let h = CropOverlay.handles(box, point: 2)
    #expect(h.count == 12)
    // within half their thickness of the box
    for r in h { #expect(box.insetBy(dx: -3 - 1e-9, dy: -3 - 1e-9).contains(r)) }
    // the top-left L straddles the corner
    #expect(h[0].origin == CGPoint(x: box.minX - 3, y: box.minY - 3) && h[0].height == 6)
    #expect(h[1].minX == box.minX - 3 && h[1].minY == box.minY + 3 && abs(h[1].maxY - (box.minY + 40)) < 1e-9)
    // the bottom-right one
    #expect(abs(h[6].maxX - (box.maxX + 3)) < 1e-9 && abs(h[6].maxY - (box.maxY + 3)) < 1e-9)
    // the edges' bars are centered on the line and along it
    #expect(abs(h[8].midX - box.midX) < 1e-9 && abs(h[8].midY - box.minY) < 1e-9)
    #expect(abs(h[11].midX - box.maxX) < 1e-9 && abs(h[11].midY - box.midY) < 1e-9)
    // a small box gets short handles
    let small = CropOverlay.handles(CGRect(x: 0, y: 0, width: 30, height: 60), point: 2)
    #expect(small[8].width == 10)
  }

  @Test func theShaderDrawsWhatShadeComputes() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let w = 48, h = 40
    let e = CropOverlay.Element(CGRect(x: 3.3, y: 4.6, width: 38.2, height: 29.9),
                                hole: CGRect(x: 12.75, y: 10.1, width: 15.5, height: 11.3),
                                color: [0.2, 0.4, 0.6, 0.7])
    let lib = try device.makeLibrary(source: CanvasShader.source, options: nil)
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = lib.makeFunction(name: "vmain")
    d.fragmentFunction = lib.makeFunction(name: "frect")
    let color = try #require(d.colorAttachments[0])
    color.pixelFormat = .rgba32Float
    color.isBlendingEnabled = true
    color.sourceRGBBlendFactor = .sourceAlpha
    color.destinationRGBBlendFactor = .oneMinusSourceAlpha
    color.sourceAlphaBlendFactor = .one
    color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    let pipeline = try device.makeRenderPipelineState(descriptor: d)
    let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
    td.storageMode = .shared
    td.usage = [.renderTarget]
    let target = try #require(device.makeTexture(descriptor: td))
    let cmd = try #require(device.makeCommandQueue()?.makeCommandBuffer())
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    pass.colorAttachments[0].storeAction = .store
    let enc = try #require(cmd.makeRenderCommandEncoder(descriptor: pass))
    enc.setRenderPipelineState(pipeline)
    var style = e
    enc.setFragmentBytes(&style, length: MemoryLayout<CropOverlay.Element>.stride, index: 0)
    // the quad as the canvas places it: the element's own, in clip space
    let q = e.quad
    var rect = SIMD4<Float>(Float(q.minX / Double(w) * 2 - 1), Float(1 - q.minY / Double(h) * 2),
                            Float(q.maxX / Double(w) * 2 - 1), Float(1 - q.maxY / Double(h) * 2))
    enc.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    enc.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()
    var out = [SIMD4<Float>](repeating: .zero, count: w * h)
    target.getBytes(&out, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    for y in 0..<h {
      for x in 0..<w {
        let want = CropOverlay.shade(e, x: x, y: y)
        let expect = SIMD4(want.x * want.w, want.y * want.w, want.z * want.w, want.w)
        let got = out[y * w + x]
        #expect((0..<4).allSatisfy { abs(got[$0] - expect[$0]) < 2e-3 }, "pixel \(x),\(y): \(got) vs \(expect)")
      }
    }
  }
  @Test func aFineGridInPlaceOfTheThirdsWhileTheAngleChanges() {
    let still = CropOverlay.elements(box: box, bounds: bounds, point: 2, dragging: false)
    let fine = CropOverlay.elements(box: box, bounds: bounds, point: 2, dragging: false, fine: true)
    let (xs, ys) = CropOverlay.fineGrid(box)
    #expect(fine.count == still.count + xs.count + ys.count)
    // square cells, 8 across the shorter side, one line through the middle
    #expect(ys.count == 7)
    #expect(xs.contains { abs($0 - box.midX) < 1e-9 } && ys.contains { abs($0 - box.midY) < 1e-9 })
    let step = box.height / 8
    for (a, b) in zip(xs, xs.dropFirst()) { #expect(abs(b - a - step) < 1e-9) }
    for x in xs { #expect(x > box.minX && x < box.maxX) }
  }

  @Test func theLineShaderDrawsWhatShadeComputes() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let w = 48, h = 40
    let lines = [CropOverlay.Line(from: CGPoint(x: 4.3, y: 30.2), to: CGPoint(x: 41.7, y: 7.9), width: 3.4,
                                  color: [0.9, 0.8, 0.7, 0.8]),
                 CropOverlay.Line(from: CGPoint(x: 20.5, y: 20.25), to: CGPoint(x: 20.5, y: 20.25), width: 9,
                                  color: [0.1, 0.2, 0.3, 0.6])]
    let lib = try device.makeLibrary(source: CanvasShader.source, options: nil)
    let d = MTLRenderPipelineDescriptor()
    d.vertexFunction = lib.makeFunction(name: "vmain")
    d.fragmentFunction = lib.makeFunction(name: "fline")
    let color = try #require(d.colorAttachments[0])
    color.pixelFormat = .rgba32Float
    let pipeline = try device.makeRenderPipelineState(descriptor: d)
    for line in lines {
      let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
      td.storageMode = .shared
      td.usage = [.renderTarget]
      let target = try #require(device.makeTexture(descriptor: td))
      let cmd = try #require(device.makeCommandQueue()?.makeCommandBuffer())
      let pass = MTLRenderPassDescriptor()
      pass.colorAttachments[0].texture = target
      pass.colorAttachments[0].loadAction = .clear
      pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
      pass.colorAttachments[0].storeAction = .store
      let enc = try #require(cmd.makeRenderCommandEncoder(descriptor: pass))
      enc.setRenderPipelineState(pipeline)
      var style = line
      enc.setFragmentBytes(&style, length: MemoryLayout<CropOverlay.Line>.stride, index: 0)
      let q = line.quad
      var rect = SIMD4<Float>(Float(q.minX / Double(w) * 2 - 1), Float(1 - q.minY / Double(h) * 2),
                              Float(q.maxX / Double(w) * 2 - 1), Float(1 - q.maxY / Double(h) * 2))
      enc.setVertexBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
      enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
      enc.endEncoding()
      cmd.commit()
      cmd.waitUntilCompleted()
      var out = [SIMD4<Float>](repeating: .zero, count: w * h)
      target.getBytes(&out, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
      var covered = 0
      for y in 0..<h {
        for x in 0..<w {
          // unblended: the shader's straight color and alpha, none where it
          // discards
          let want = line.shade(x: x, y: y)
          let got = out[y * w + x]
          if want.w > 0 {
            covered += 1
            for i in 0..<3 { #expect(abs(got[i] - want[i]) < 2e-3, "pixel \(x),\(y): \(got) vs \(want)") }
          }
          #expect(abs(got.w - want.w) < 2e-3, "pixel \(x),\(y): \(got) vs \(want)")
        }
      }
      #expect(covered > 20)
    }
  }

  /// O steps through Lightroom's overlays and back to the first; each
  /// draws its own lines while the box is held, none draws none
  @Test func theGuidesCycleAndDrawTheirLines() {
    #expect(CropGuide.thirds.next == .goldenRatio && CropGuide.goldenRatio.next == .grid)
    #expect(CropGuide.grid.next == CropGuide.none && CropGuide.none.next == .thirds)
    let still = CropOverlay.elements(box: box, bounds: bounds, point: 2, dragging: false, guide: .grid)
    #expect(CropOverlay.elements(box: box, bounds: bounds, point: 2, dragging: true, guide: .none).count == still.count)
    let golden = CropGuide.goldenRatio.lines(box)
    #expect(abs(golden.vertical[0] - (box.minX + box.width * 0.381966)) < 1e-3)
    #expect(abs(golden.horizontal[1] - (box.minY + box.height * 0.618034)) < 1e-3)
    #expect(CropOverlay.elements(box: box, bounds: bounds, point: 2, dragging: true, guide: .goldenRatio).count == still.count + 4)
    let (xs, ys) = CropOverlay.fineGrid(box)
    #expect(CropOverlay.elements(box: box, bounds: bounds, point: 2, dragging: true, guide: .grid).count
      == still.count + xs.count + ys.count)
  }
}
