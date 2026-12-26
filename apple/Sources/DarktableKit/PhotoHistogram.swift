import CoreGraphics
import Foundation
import Metal

/// the photo's histogram as Adjust shows it: how many pixels have each of
/// the 256 codes an 8-bit sRGB export would give them, per channel. those
/// are the codes DisplayClipping judges by, and it counts the pixels that
/// clip at either end with DisplayClipping's own rule
public struct PhotoHistogram: Equatable, Sendable {
  public static let binCount = 256
  /// pixels by code: red, green, blue
  public let channels: [[UInt32]]
  /// pixels DisplayClipping marks at each end
  public let highlights, shadows: UInt32

  /// `counts`: the three channels' bins one after another, then the
  /// highlights and shadows, as HistogramBinner's shader leaves them
  public init(counts: [UInt32]) {
    precondition(counts.count == 3 * Self.binCount + 2)
    channels = (0..<3).map { Array(counts[$0 * Self.binCount..<($0 + 1) * Self.binCount]) }
    highlights = counts[3 * Self.binCount]
    shadows = counts[3 * Self.binCount + 1]
  }

  /// how much of the photo clips at an end before that is worth a warning:
  /// nearly every photo has a glint or a dark crack that does, and lit for
  /// those a triangle says nothing. a share, so that a draft or a small
  /// render says what the full one does
  public static let clippedShare = 0.001

  /// the ends where the photo clips by clippedShare or more. Show Clipping
  /// marks every pixel that does, however few
  public var clipping: ClippingEnds {
    let pixels = pixels
    func clips(_ n: UInt32) -> Bool { n > 0 && Double(n) / pixels >= Self.clippedShare }
    var ends: ClippingEnds = []
    if clips(highlights) { ends.insert(.highlights) }
    if clips(shadows) { ends.insert(.shadows) }
    return ends
  }

  // each pixel is in one bin of a channel
  private var pixels: Double { Double(channels[0].reduce(0) { $0 + Int($1) }) }

  /// what reaches the graph's top, as a share of the pixels, so that a
  /// draft can be drawn at a full frame's. it is not set by the tallest
  /// bin: a blown sky or a border would flatten the rest. it is 1.5 times
  /// the 12th tallest away from the ends, or the tallest where that is
  /// lower. 0 without pixels
  public var scale: Double {
    let smooth = channels.map(Self.smoothed)
    let last = Self.binCount - 1
    let tallest = (1..<last).map { k in smooth.map { $0[k] }.max() ?? 0 }.sorted(by: >)
    var top = min(tallest[0], 1.5 * tallest[11])
    // a few codes only, as in a test image: the tallest
    if top <= 0 { top = tallest[0] }
    // nothing but black and white
    if top <= 0 { top = smooth.map { max($0[0], $0[last]) }.max() ?? 0 }
    return top > 0 ? top / pixels : 0
  }

  /// each channel's height by code, 0-1, all on one linear scale, as
  /// Lightroom draws them (a logarithm, as behind the curves, fills the
  /// graph with the few pixels far from the bulk). what is higher than
  /// `scale` is cut off at the top
  public func heights(at scale: Double) -> [[Double]] {
    let smooth = channels.map(Self.smoothed)
    let top = scale * pixels
    guard top > 0 else { return smooth.map { $0.map { min(1, $0) } } }
    return smooth.map { $0.map { min(1, $0 / top) } }
  }

  /// at its own scale
  public var heights: [[Double]] { heights(at: scale) }

  /// a draft has a sixteenth of the pixels, and more noise from bin to
  /// bin: evened out a little, the shape does not shiver during a drag. the
  /// ends stay as they are, with what is clipped there
  private static func smoothed(_ bins: [UInt32]) -> [Double] {
    let last = bins.count - 1
    return bins.indices.map { k in
      if k == 0 || k == last { return Double(bins[k]) }
      var sum = 0.0, weight = 0.0
      for (d, w) in [(-2, 1.0), (-1, 4), (0, 6), (1, 4), (2, 1)] where k + d > 0 && k + d < last {
        sum += w * Double(bins[k + d])
        weight += w
      }
      return sum / weight
    }
  }
}

/// the histogram's shapes. drawn in this order, each opaque over the ones
/// before, they show red, green and blue added together: where two meet
/// their mix, where all three do gray
public enum HistogramPart: Int, CaseIterable, Sendable {
  case red, green, blue, yellow, magenta, cyan, gray

  var channels: [Int] {
    switch self {
    case .red: [0]
    case .green: [1]
    case .blue: [2]
    case .yellow: [0, 1]
    case .magenta: [0, 2]
    case .cyan: [1, 2]
    case .gray: [0, 1, 2]
    }
  }

  /// softer than the pure colors, which would shout beside the photo
  public func color(dark: Bool) -> Contrast.RGB {
    switch (self, dark) {
    case (.red, true): Contrast.RGB(0.80, 0.30, 0.28)
    case (.green, true): Contrast.RGB(0.32, 0.62, 0.34)
    case (.blue, true): Contrast.RGB(0.30, 0.46, 0.88)
    case (.yellow, true): Contrast.RGB(0.76, 0.69, 0.33)
    case (.magenta, true): Contrast.RGB(0.74, 0.40, 0.72)
    case (.cyan, true): Contrast.RGB(0.34, 0.68, 0.74)
    case (.gray, true): Contrast.RGB(white: 0.58)
    case (.red, false): Contrast.RGB(0.90, 0.46, 0.43)
    case (.green, false): Contrast.RGB(0.42, 0.73, 0.45)
    case (.blue, false): Contrast.RGB(0.45, 0.60, 0.94)
    case (.yellow, false): Contrast.RGB(0.84, 0.75, 0.36)
    case (.magenta, false): Contrast.RGB(0.84, 0.52, 0.81)
    case (.cyan, false): Contrast.RGB(0.40, 0.76, 0.81)
    case (.gray, false): Contrast.RGB(white: 0.72)
    }
  }
}

/// the histogram as paths, y up, for layers to draw. made on a worker
public struct HistogramDrawing: @unchecked Sendable {
  /// by HistogramPart; nil where there is nothing to draw
  public let fills: [CGPath?]
  /// along the top of all of them
  public let outline: CGPath
  /// red, green and blue are the same: a black-and-white photo, one gray
  /// shape
  public let neutral: Bool

  /// `scale`: the histogram's own if nil
  public init(_ histogram: PhotoHistogram, scale: Double? = nil, size: CGSize) {
    let heights = histogram.heights(at: scale ?? histogram.scale)
    let n = PhotoHistogram.binCount
    // black-and-white film and print profiles are not neutral to the last
    // code: within a hundredth of the shape's area
    let area = heights.joined().reduce(0, +) / 3
    let apart = (0..<n).reduce(0.0) { sum, k in
      let v = heights.map { $0[k] }
      return sum + v.max()! - v.min()!
    }
    let neutral = apart <= 0.01 * area
    func line(_ value: (Int) -> Double) -> [CGPoint] {
      (0..<n).map { CGPoint(x: size.width * Double($0) / Double(n - 1), y: size.height * value($0)) }
    }
    fills = HistogramPart.allCases.map { part in
      if neutral && part != .gray { return nil }
      let path = CGMutablePath()
      path.move(to: .zero)
      for p in line({ k in part.channels.map { heights[$0][k] }.min()! }) { path.addLine(to: p) }
      path.addLine(to: CGPoint(x: size.width, y: 0))
      path.closeSubpath()
      return path
    }
    let path = CGMutablePath()
    path.addLines(between: line { k in heights.map { $0[k] }.max()! })
    outline = path
    self.neutral = neutral
  }
}

/// counts a frame's pixels on the GPU, where they already are
public final class HistogramBinner {
  public let device: MTLDevice
  private let queue: MTLCommandQueue
  private let pipeline: MTLComputePipelineState
  private let counts: MTLBuffer
  private static let length = 3 * PhotoHistogram.binCount + 2

  static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // DisplayClipping's thresholds
    struct Ends { float highlight; float shadow; };

    kernel void bins(texture2d<float, access::read> frame [[texture(0)]],
                     device atomic_uint *counts [[buffer(0)]], constant Ends &ends [[buffer(1)]],
                     uint2 at [[thread_position_in_grid]]) {
      float3 c = frame.read(at).rgb;
      // to sRGB's codes. fmax takes a NaN to 0
      float3 v = clamp(fmax(c, 0.0), 0.0, 1.0);
      v = select(1.055 * pow(v, 1 / 2.4) - 0.055, 12.92 * v, v <= 0.0031308);
      uint3 k = uint3(v * 255 + 0.5);
      for (uint i = 0; i < 3; i++) atomic_fetch_add_explicit(&counts[256 * i + k[i]], 1, memory_order_relaxed);
      // DisplayClipping.mark()
      if (any(c >= ends.highlight)) atomic_fetch_add_explicit(&counts[768], 1, memory_order_relaxed);
      else if (all(c <= ends.shadow)) atomic_fetch_add_explicit(&counts[769], 1, memory_order_relaxed);
    }
    """

  /// it compiles its shader, tens of ms the first time: on a worker
  public init?(device: MTLDevice) {
    guard let queue = device.makeCommandQueue(),
          let bins = try? device.makeLibrary(source: Self.source, options: nil).makeFunction(name: "bins"),
          let pipeline = try? device.makeComputePipelineState(function: bins),
          let counts = device.makeBuffer(length: Self.length * 4, options: .storageModeShared) else { return nil }
    self.device = device
    self.queue = queue
    self.pipeline = pipeline
    self.counts = counts
  }

  /// the frame's histogram. it waits for the GPU: on a worker, one at a time
  public func histogram(of frame: MTLTexture) -> PhotoHistogram? {
    memset(counts.contents(), 0, counts.length)
    guard let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { return nil }
    var ends = SIMD2(DisplayClipping.highlight, DisplayClipping.shadow)
    enc.setComputePipelineState(pipeline)
    enc.setTexture(frame, index: 0)
    enc.setBuffer(counts, offset: 0, index: 0)
    enc.setBytes(&ends, length: MemoryLayout.size(ofValue: ends), index: 1)
    enc.dispatchThreads(MTLSize(width: frame.width, height: frame.height, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth,
                                                       height: pipeline.maxTotalThreadsPerThreadgroup / pipeline.threadExecutionWidth,
                                                       depth: 1))
    enc.endEncoding()
    cmd.commit()
    cmd.waitUntilCompleted()
    guard cmd.status == .completed else { return nil }
    let p = counts.contents().bindMemory(to: UInt32.self, capacity: Self.length)
    return PhotoHistogram(counts: Array(UnsafeBufferPointer(start: p, count: Self.length)))
  }

  /// a frame's pixels as a texture, for a frame the canvas does not show
  public static func texture(of frame: Frame, on device: MTLDevice) -> MTLTexture? {
    guard let base = frame.pixels.baseAddress else { return nil }
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: frame.width,
                                                     height: frame.height, mipmapped: false)
    d.usage = .shaderRead
    d.storageMode = .shared
    let texture = device.makeTexture(descriptor: d)
    texture?.replace(region: MTLRegionMake2D(0, 0, frame.width, frame.height), mipmapLevel: 0, withBytes: base,
                     bytesPerRow: frame.width * 16)
    return texture
  }
}
