import Foundation
import Synchronization
import Testing
@testable import DarktableKit

/// which passes the render loop makes, in the orders the window asks
@Suite(.serialized) @MainActor struct RenderLoopTests {
  final class Log: Sendable {
    struct Entries { var widths: [Int] = [], collected = 0 }
    let entries = Mutex(Entries())
    var widths: [Int] { entries.withLock { $0.widths } }
    var collected: Int { entries.withLock { $0.collected } }
  }

  let log = Log(), session: EditSession, loop: RenderLoop

  init() throws {
    session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 600, height: 400)
    loop = RenderLoop(session: session) { [log] frame, _ in log.entries.withLock { $0.widths.append(frame.width) } }
      collect: { [log] in log.entries.withLock { $0.collected += 1 } }
  }

  func until(_ what: () -> Bool) async {
    for _ in 0..<6000 where !what() { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(what(), "\(log.widths) \(log.collected)")
  }

  var isSharp: [Bool] { log.widths.map { $0 > 300 } }

  // a photo opened with its preview on the canvas
  @Test func aSharpFrameCollectsTheCurvesHistogramsToo() async {
    defer { loop.stop() }
    loop.renderSharpNext()
    await until { log.collected == 1 }
    #expect(isSharp == [true])
  }


  // the filmstrip's edge dragged and put back, then a slider
  @Test func askedForWithNothingNewItDoesNotMakeTheNextChangeSharp() async {
    defer { loop.stop() }
    loop.renderSharpNext()
    await until { log.collected == 1 }
    session.setViewport(width: 600, height: 400)
    loop.renderSharpNext()
    loop.pause()
    loop.resume()
    session.set(op: "exposure", field: "exposure", value: 2)
    loop.kick()
    await until { log.collected == 2 }
    // the draft collected none: only the frame that followed it
    #expect(isSharp == [true, false, true])
    // and one asked for with a change still is
    session.set(op: "exposure", field: "exposure", value: 1)
    loop.renderSharpNext()
    await until { log.collected == 3 }
    #expect(isSharp == [true, false, true, true])
  }

  // changed while the grid was in front
  @Test func whatChangedWhilePausedComesSharp() async {
    defer { loop.stop() }
    loop.renderSharpNext()
    await until { log.collected == 1 }
    loop.pause()
    session.set(op: "exposure", field: "exposure", value: 2)
    loop.kick()
    loop.resume()
    await until { log.collected == 2 }
    #expect(isSharp == [true, true])
  }

  @Test func aPreviewStandsInUntilTheRender() {
    // under the last photo's frames, zoomed or not, and on a canvas that
    // was cleared when it took too long
    #expect(PhotoStage.lastPhoto.takesPreview && PhotoStage.nothing.takesPreview && PhotoStage.preview.takesPreview)
    #expect(!PhotoStage.render.takesPreview)
  }
}
