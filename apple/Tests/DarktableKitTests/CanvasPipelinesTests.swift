import Foundation
import Metal
import Testing
@testable import DarktableKit

@Suite struct CanvasPipelinesTests {
  /// a source Metal has not compiled before, as after an update that
  /// changed the shaders: the compile then takes 350-400 ms
  private func uncached() -> String {
    "// \(UUID().uuidString)\n" + CanvasShader.source
  }

  @Test func everyPipelineBuildsFromOneCompile() async throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let p = try await CanvasPipelines.load(device: device, pixelFormat: .rgba16Float)
    #expect(p.image.pipeline.device === device)
    for s in [p.raw, p.outline, p.line, p.rect] { #expect(s.device === device) }
  }

  /// the main actor gets turns while an uncached source compiles: it is
  /// not held for the compile. (a heartbeat's worst gap would be the
  /// direct measure, but tests running alongside take the main actor too)
  @MainActor @Test func compilesOffTheMainThread() async throws {
    final class Span { var start, end: ContinuousClock.Instant? }
    let device = try #require(MTLCreateSystemDefaultDevice())
    let span = Span()
    let source = uncached()
    let load = Task {
      span.start = .now
      // after a failure too, or the loop below never ends
      defer { span.end = .now }
      _ = try await CanvasPipelines.load(device: device, pixelFormat: .rgba16Float, source: source)
    }
    var turns: [ContinuousClock.Instant] = []
    while span.end == nil {
      try await Task.sleep(for: .milliseconds(2))
      turns.append(.now)
    }
    try await load.value
    let start = try #require(span.start), end = try #require(span.end)
    #expect(turns.contains { $0 > start && $0 < end })
  }
}
