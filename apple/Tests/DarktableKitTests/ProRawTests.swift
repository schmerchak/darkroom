import Foundation
import Testing
@testable import DarktableKit

/// an iPhone's 48 MP ProRAW, compressed with JPEG XL, which the repository does
/// not carry: this runs when examples/IMG_3751.DNG is there
enum ProRawFixture {
  static let source = Fixture.repo.appending(path: "examples/IMG_3751.DNG")
  static var present: Bool { FileManager.default.fileExists(atPath: source.path) }

  // a fresh copy each time: darktable writes an XMP beside it
  static var raw: String {
    let copy = Fixture.scratch.appending(path: "proraw-\(UUID().uuidString).DNG")
    try! FileManager.default.copyItem(at: source, to: copy)
    return copy.path
  }
}

@Suite(.serialized, .enabled(if: ProRawFixture.present, "examples/IMG_3751.DNG is not there")) @MainActor
struct ProRawTests {
  @Test func opensAndRenders() throws {
    let s = try #require(Fixture.engine.open(path: ProRawFixture.raw))
    // demosaiced by the phone
    #expect(s.image.isDisjoint(with: [.bayer, .xtrans, .bayer4]))
    s.setViewport(width: 1200, height: 1200)
    let frame = try #require(s.render())
    #expect(frame.width == 1200 && frame.height == 900)
    let level = meanLevel(frame)
    #expect(level > 0.02 && level < 0.6)
  }
}
