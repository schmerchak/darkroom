import Foundation
import Testing

/// scripts/keep-prefs, which leaves the user's preferences as they were after
/// a check has run the app: here on a domain of its own, with no app
struct KeepPrefsTests {
  // a path is a domain too: a file there
  let domain = Fixture.suite()
  let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../scripts/keep-prefs").standardized
  let before: Data

  init() throws {
    for value in [["size", "-float", "160"], ["count", "-int", "1"], ["on", "-bool", "true"], ["name", "-string", "160"],
                  ["data", "-data", "0a0b"], ["frames", "-array", "a b", "<real>1</real>"]] {
      try Self.run("/usr/bin/defaults", ["write", domain] + value)
    }
    before = try Self.run("/usr/bin/defaults", ["export", domain, "-"]).output
  }

  @discardableResult
  static func run(_ tool: String, _ arguments: [String], _ environment: [String: String] = [:]) throws -> (output: Data, status: Int32) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(filePath: tool)
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (output, process.terminationStatus)
  }

  /// changes, adds and removes preferences, as an app does, then this
  func change(_ then: String) -> [String] {
    ["sh", "-c", """
    defaults write \(domain) size -string 160; defaults write \(domain) count -float 1
    defaults write \(domain) "a new one" -int 3; defaults delete \(domain) on; \(then)
    """]
  }

  func stored() throws -> Data { try Self.run("/usr/bin/defaults", ["export", domain, "-"]).output }

  @Test(arguments: [("exit 0", Int32(0)), ("exit 3", 3), ("kill -TERM $$", 143)])
  func theyAreBackHoweverTheCommandEnds(_ then: String, _ status: Int32) throws {
    let run = try Self.run(script.path, change(then), ["KEEP_PREFS_DOMAIN": domain])
    #expect(run.status == status, "\(String(decoding: run.output, as: UTF8.self))")
    #expect(try stored() == before)
  }

  /// keep-prefs itself is killed, with no chance to do anything
  @Test func theyAreBackAfterAKill() async throws {
    let run = try Self.run(script.path, change("kill -KILL $PPID"), ["KEEP_PREFS_DOMAIN": domain])
    #expect(run.status == SIGKILL)
    #expect(try await eventually { try self.stored() == self.before })
  }

  /// nothing was left to put them back: the next run does
  @Test func theNextRunPutsBackWhatAnEarlierOneLeft() throws {
    let saved = domain + ".saved.plist"
    try before.write(to: URL(filePath: saved))
    try Self.run("/usr/bin/defaults", ["write", domain, "size", "-int", "9"])
    let run = try Self.run(script.path, ["true"], ["KEEP_PREFS_DOMAIN": domain])
    #expect(run.status == 0)
    #expect(try stored() == before)
    #expect(!FileManager.default.fileExists(atPath: saved))
  }

  func eventually(_ done: () throws -> Bool) async throws -> Bool {
    let end = ContinuousClock.now + .seconds(30)
    while ContinuousClock.now < end {
      if try done() { return true }
      try await Task.sleep(for: .milliseconds(50))
    }
    return false
  }
}
