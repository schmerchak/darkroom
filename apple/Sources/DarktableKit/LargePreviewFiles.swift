import CDTEngine
import CoreImage
import Foundation
import ImageIO
import Metal
import Synchronization

/// a photo's picture for the canvas, ready to be drawn: extended linear sRGB,
/// sixteen bits a value, with its mipmaps. turned as the photo is
public struct LargePreview: @unchecked Sendable {
  public let texture: MTLTexture
  /// darktable's render, and not the camera's picture
  public let isRender: Bool

  public init(texture: MTLTexture, isRender: Bool) { (self.texture, self.isRender) = (texture, isRender) }

  /// the longest side they are made at: about this display's, whatever the
  /// window's size, so that no resize makes one stale
  public static let side = 3000

  var bytes: Int { texture.allocatedSize }
}

/// writes and reads large previews: HEIC with ten bits a value, as eight show
/// bands in a sky. by way of Core Image, whose decoder is the hardware's and
/// leaves its picture on the GPU: 10 ms for 3000 x 2000 pixels, where ImageIO
/// took 250 ms to the same texture
final class PreviewCodec: @unchecked Sendable {
  static let quality = 0.75

  let device: MTLDevice
  private let queue: MTLCommandQueue
  /// made by the first worker that needs it, and not on the main thread
  private let made = Mutex<CIContext?>(nil)
  private let canvasSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
  private let fileSpace = CGColorSpace(name: CGColorSpace.displayP3)!

  init?(device: MTLDevice) {
    guard let queue = device.makeCommandQueue() else { return nil }
    (self.device, self.queue) = (device, queue)
  }

  private var context: CIContext {
    made.withLock { made in
      if let made { return made }
      let context = CIContext(mtlCommandQueue: queue, options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false,
                                                                .highQualityDownsample: true])
      made = context
      return context
    }
  }

  /// `pixels`: four floats each, in extended linear sRGB, from the top left
  func encode(pixels: Data, width: Int, height: Int) -> Data? {
    encode(CIImage(bitmapData: pixels, bytesPerRow: width * 16, size: CGSize(width: width, height: height), format: .RGBAf,
                   colorSpace: canvasSpace))
  }

  /// a frame of the canvas
  func encode(_ texture: MTLTexture) -> Data? {
    guard let image = CIImage(mtlTexture: texture, options: [.colorSpace: canvasSpace]) else { return nil }
    // a texture's rows are taken to go upwards
    return encode(image.oriented(.downMirrored))
  }

  private func encode(_ image: CIImage) -> Data? {
    let quality = kCGImageDestinationLossyCompressionQuality as String
    // darktable leaves the fourth value at 0, which would be a clear picture
    return try? context.heif10Representation(of: image.settingAlphaOne(in: image.extent), colorSpace: fileSpace,
                                             options: [CIImageRepresentationOption(rawValue: quality): Self.quality])
  }

  /// no side longer than `side`, and never enlarged
  func decode(_ data: Data, side: Int, turned: Orientation = .none) -> MTLTexture? {
    // turned by what the library says, not by what the file does
    guard var image = CIImage(data: data, options: [.applyOrientationProperty: false]) else { return nil }
    let scale = Double(side) / max(image.extent.width, image.extent.height)
    if scale < 1 { image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true) }
    image = image.oriented(turned.exif)
    let extent = image.extent
    let w = max(1, Int(extent.width.rounded())), h = max(1, Int(extent.height.rounded()))
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: true)
    d.usage = [.shaderRead, .shaderWrite, .renderTarget]
    d.storageMode = .private
    guard let texture = device.makeTexture(descriptor: d) else { return nil }
    let to = CIRenderDestination(mtlTexture: texture, commandBuffer: nil)
    to.colorSpace = canvasSpace
    to.isFlipped = true
    // a scaled picture's edges are mixed with nothing, which shows as a line
    guard let task = try? context.startTask(toRender: image.clampedToExtent(), from: CGRect(x: extent.minX, y: extent.minY, width: Double(w), height: Double(h)),
                                            to: to, at: .zero),
          (try? task.waitUntilCompleted()) != nil else { return nil }
    if texture.mipmapLevelCount > 1, let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() {
      blit.generateMipmaps(for: texture)
      blit.endEncoding()
      cmd.commit()
      cmd.waitUntilCompleted()
    }
    return texture
  }
}

extension Orientation {
  /// the same turn as EXIF names it: x and y trade places after the mirrorings
  var exif: CGImagePropertyOrientation {
    switch rawValue {
    case Self.flipX: .upMirrored
    case Self.flipX | Self.flipY: .down
    case Self.flipY: .downMirrored
    case Self.swapXY: .leftMirrored
    case Self.swapXY | Self.flipY: .right
    case Self.swapXY | Self.flipX | Self.flipY: .rightMirrored
    case Self.swapXY | Self.flipX: .left
    default: .up
    }
  }
}
