import Foundation
import Testing
@testable import DarktableKit

/// darktable can be started once per process, so every test shares one engine
enum Fixture {
  static let repo = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  static let scratch: URL = {
    let url = FileManager.default.temporaryDirectory
      .appending(path: "dtengine-tests-\(ProcessInfo.processInfo.processIdentifier)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }()

  // a copy, since darktable writes an XMP sidecar next to what it imports
  static let raw: String = {
    let copy = scratch.appending(path: "mire1.cr2")
    try! FileManager.default.copyItem(
      at: repo.appending(path: "src/tests/integration/images/mire1.cr2"), to: copy)
    return copy.path
  }()

  static let engine: Engine = {
    let config = scratch.appending(path: "config")
    try! FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    return try! Engine(root: repo.appending(path: "build").path,
                       configDirectory: config.path,
                       library: ":memory:")
  }()
}

/// mean of the RGB channels, a rough brightness
func meanLevel(_ frame: Frame) -> Double {
  let px = frame.pixels
  var sum = 0.0
  for i in stride(from: 0, to: px.count, by: 4) {
    sum += Double(px[i] + px[i + 1] + px[i + 2])
  }
  return sum / Double(px.count / 4 * 3)
}

@Suite(.serialized)
struct EngineTests {
  @Test func opensAndRendersIntoViewport() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    let frame = try #require(session.render())
    #expect(frame.width > 0 && frame.width <= 800)
    #expect(frame.height > 0 && frame.height <= 600)
    // fit: one side fills the viewport
    #expect(frame.width >= 798 || frame.height >= 598)
    #expect(frame.pixels.count == frame.width * frame.height * 4)
    #expect(meanLevel(frame) > 0.01)
  }

  @Test func openingAMissingFileFails() {
    #expect(Fixture.engine.open(path: "/nonexistent.cr2") == nil)
  }

  @Test func exposureRangeComesFromIntrospection() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let range = try #require(session.range(op: "exposure", field: "exposure"))
    #expect(range.min == -18 && range.max == 18)
    #expect(session.range(op: "exposure", field: "nonexistent") == nil)
    #expect(session.range(op: "nonexistent", field: "exposure") == nil)
  }

  @Test func queuedValueIsReadBackAndClamped() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let before = session.generation
    #expect(session.set(op: "exposure", field: "exposure", value: 1.25))
    #expect(session.generation > before)
    #expect(session.get(op: "exposure", field: "exposure") == 1.25)
    #expect(session.set(op: "exposure", field: "exposure", value: 100))
    #expect(session.get(op: "exposure", field: "exposure") == 18)
  }

  @Test func raisingExposureBrightensTheRender() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 800, height: 600)
    let start = try #require(session.get(op: "exposure", field: "exposure"))
    let base = try #require(session.render())

    session.set(op: "exposure", field: "exposure", value: start + 1)
    let brighter = try #require(session.render())
    #expect(brighter.generation == session.generation)
    #expect(meanLevel(brighter) > meanLevel(base) * 1.1)
  }

  @Test func editRenderIsFasterThanFirstRender() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 1600, height: 1200)
    let clock = ContinuousClock()
    let first = clock.measure { _ = session.render() }
    var edits: [Duration] = []
    for i in 1...5 {
      session.set(op: "exposure", field: "exposure", value: Float(i) * 0.1)
      edits.append(clock.measure { _ = session.render() })
    }
    let median = edits.sorted()[edits.count / 2]
    print("[timing] first render \(first), median exposure edit \(median), all \(edits)")
    #expect(median < first)
  }
}
