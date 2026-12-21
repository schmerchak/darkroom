import Foundation
import Testing
@testable import DarktableKit

/// writes a frame as raw floats when DTENGINE_DUMP names a file, so renders
/// from two runs (such as OpenCL on and off) can be compared
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DTENGINE_DUMP"] != nil))
func dumpFrame() throws {
  let session = try #require(Fixture.engine.open(path: Fixture.raw))
  session.setViewport(width: 800, height: 600)
  let frame = try #require(session.render())
  let path = ProcessInfo.processInfo.environment["DTENGINE_DUMP"]!
  let header = "\(frame.width) \(frame.height)\n".data(using: .utf8)!
  try (header + Data(buffer: frame.pixels)).write(to: URL(filePath: path))
}
