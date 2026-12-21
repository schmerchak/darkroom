import Foundation
import Testing
@testable import DarktableKit

@Suite(.serialized) @MainActor
struct SaveTests {
  func historyEnd(_ path: String) throws -> Int {
    let xmp = try String(contentsOfFile: path + ".xmp", encoding: .utf8)
    let range = try #require(xmp.range(of: #"darktable:history_end="(\d+)""#, options: .regularExpression))
    return Int(xmp[range].filter(\.isNumber))!
  }

  // the edit is queued and never rendered: a quit right after a drag
  @Test func savingKeepsAQueuedEdit() throws {
    let path = Fixture.raw
    let s = try #require(Fixture.engine.open(path: path))
    let before = try historyEnd(path)
    #expect(s.set(op: "exposure", field: "exposure", value: 1.5))
    #expect(s.save())
    #expect(try historyEnd(path) > before)
    let reopened = try #require(Fixture.engine.open(path: path))
    #expect(reopened.get(op: "exposure", field: "exposure") == 1.5)
    // still open, it keeps the edit for its next render
    #expect(s.get(op: "exposure", field: "exposure") == 1.5)
  }

  @Test func closingSavesAQueuedEdit() throws {
    let path = Fixture.raw
    do {
      let s = try #require(Fixture.engine.open(path: path))
      #expect(s.set(op: "exposure", field: "exposure", value: -0.5))
    }
    let reopened = try #require(Fixture.engine.open(path: path))
    #expect(reopened.get(op: "exposure", field: "exposure") == -0.5)
  }
}
