import Foundation
import Testing
@testable import DarktableKit

struct CanvasBackgroundTests {
  /// the grays are spaced by lightness: middle gray is L* 50, sRGB 119
  @Test func theGraysAreDefinedByLightness() {
    let expected: [CanvasBackground: (lightness: Double, srgb: Int)] = [
      .black: (0, 0), .darkGray: (20, 48), .standard: (39.6, 93), .middleGray: (50, 119),
      .lightGray: (80, 198), .white: (100, 255),
    ]
    for b in CanvasBackground.allCases {
      let e = try! #require(expected[b])
      let y = Double(b.linear), lightness = StockTones.lightness(y) * 100
      #expect(abs(lightness - e.lightness) < 0.05, "\(b): L* \(lightness)")
      let srgb = Int(((y <= 0.0031308 ? 12.92 * y : 1.055 * pow(y, 1 / 2.4) - 0.055) * 255).rounded())
      #expect(srgb == e.srgb, "\(b): sRGB \(srgb)")
      #expect(b.rgba == [b.linear, b.linear, b.linear, 1])
    }
    #expect(abs(CanvasBackground.middleGray.linear - 0.18419) < 1e-4)
  }

  /// today's gray stays the default, under the key it is stored by
  @Test func theDefaultIsTheGrayTheCanvasHad() {
    #expect(CanvasBackground.standard.linear == 0.11)
    #expect(CanvasBackground(rawValue: "default") == .standard)
    #expect(CanvasBackground.allCases.map(\.rawValue).count == Set(CanvasBackground.allCases.map(\.rawValue)).count)
  }

  /// on each background the canvas past the image is exactly that gray,
  /// and a pixel the image's edge crosses is the image blended with the
  /// same gray by how much of it the image covers
  @Test(arguments: CanvasBackground.allCases)
  func theEdgesBlendWithTheBackground(_ background: CanvasBackground) throws {
    let draw = try CanvasDraw()
    let image = CGSize(width: 391, height: 263)
    let z = CanvasZoom(canvas: CGSize(width: 160, height: 100), image: image)
    let o = CanvasLayout.outline(z)
    // the outline must cross pixels for the blend to be tested
    #expect(o.minY.rounded() != o.minY || o.minX.rounded() != o.minX)
    let gray: Float = 0.37
    let w = Int(image.width * z.scale), h = Int(image.height * z.scale)
    let region = FrameRegion(x: 0, y: 0, width: w, height: h, scale: z.scale, imageWidth: Int(image.width),
                             imageHeight: Int(image.height), left: 0.5 - 0.5 / z.scale, top: 0.5 - 0.5 / z.scale)
    let tex = try draw.texture([SIMD4<Float>](repeating: [gray, gray, gray, 1], count: w * h), width: w, height: h)
    let b = background.linear
    let px = try draw.draw(z, whole: CanvasFrame(texture: tex, region: region, orientation: .none),
                           backdrop: background.rgba)
    var blended = 0
    for y in 0..<Int(z.canvas.height) {
      for x in 0..<Int(z.canvas.width) {
        let cx = max(0, min(Double(x + 1), o.maxX) - max(Double(x), o.minX))
        let cy = max(0, min(Double(y + 1), o.maxY) - max(Double(y), o.minY))
        let cover = Float(cx * cy)
        if cover > 0, cover < 1 { blended += 1 }
        let v = px[y * Int(z.canvas.width) + x]
        let want = b * (1 - cover) + gray * cover
        // the shader returns half floats, as the canvas's own target holds
        #expect(abs(v.x - want) < 2e-4 && v.x == v.y && v.y == v.z, "(\(x), \(y)): \(v.x), want \(want)")
        if cover == 0 { #expect(v.x == b || v.x == Float(Float16(b)), "(\(x), \(y)): \(v.x), want \(b)") }
      }
    }
    #expect(blended > 0)
  }
}
