import Dispatch
import Metal

/// the canvas's render pipelines, all from one compile of its shaders. the
/// compile takes 350-400 ms whenever Metal's cache has no copy of the
/// source, as on the first launch after an update that changed it, so
/// they are made on a worker and the canvas draws once they are ready
public struct CanvasPipelines: @unchecked Sendable {
  /// the image inside its outline (CanvasImageRenderer)
  public let image: CanvasImageRenderer
  /// where the sensor clipped
  public let raw: MTLRenderPipelineState
  /// the areas picked for a module to measure (PickOutline)
  public let outline: MTLRenderPipelineState
  /// crop mode's straighten line (CropOverlay.Line)
  public let line: MTLRenderPipelineState
  /// crop mode's box, its shade and handles (CropOverlay.Element)
  public let rect: MTLRenderPipelineState

  public init(device: MTLDevice, pixelFormat: MTLPixelFormat, source: String = CanvasShader.source) throws {
    let lib = try device.makeLibrary(source: source, options: nil)
    image = try CanvasImageRenderer(device: device, library: lib, pixelFormat: pixelFormat)
    func pipeline(_ vertex: String, _ fragment: String, blended: Bool) throws -> MTLRenderPipelineState {
      let d = MTLRenderPipelineDescriptor()
      d.vertexFunction = lib.makeFunction(name: vertex)
      d.fragmentFunction = lib.makeFunction(name: fragment)
      let color = d.colorAttachments[0]!
      color.pixelFormat = pixelFormat
      if blended {
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .sourceAlpha
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
      }
      return try device.makeRenderPipelineState(descriptor: d)
    }
    raw = try pipeline("vframe", "fraw", blended: false)
    outline = try pipeline("vmain", "foutline", blended: true)
    line = try pipeline("vmain", "fline", blended: true)
    rect = try pipeline("vmain", "frect", blended: true)
  }

  /// made on a worker, whichever actor asks
  public static func load(device: MTLDevice, pixelFormat: MTLPixelFormat,
                          source: String = CanvasShader.source) async throws -> CanvasPipelines {
    nonisolated(unsafe) let device = device
    return try await withCheckedThrowingContinuation { done in
      DispatchQueue.global(qos: .userInitiated).async {
        done.resume(with: Result { try CanvasPipelines(device: device, pixelFormat: pixelFormat, source: source) })
      }
    }
  }
}
