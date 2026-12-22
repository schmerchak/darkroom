import Foundation
import Testing
@testable import DarktableKit

/// the test-only automation channel: off unless asked for, on a unix
/// socket in a directory only its user can enter, answering only its user
struct AutomationTests {
  /// a fresh directory for a socket, with the given permissions. short:
  /// a socket's path holds 103 bytes at most
  static func directory(mode: mode_t = 0o700) -> String {
    let path = "/tmp/dk-\(getpid())-\(UInt32.random(in: 0...UInt32.max))"
    #expect(mkdir(path, mode) == 0)
    // mkdir applies the umask
    #expect(chmod(path, mode) == 0)
    return path
  }

  static func echo() -> AutomationChannel.Handler {
    { request in
      if request.command == "fail" { return .failure("asked to fail") }
      return .success(["command": .string(request.command), "args": .object(request.arguments)])
    }
  }

  @Test func offUnlessTheEnvironmentAsks() {
    #expect(AutomationChannel.socketPath(environment: [:]) == nil)
    #expect(AutomationChannel.socketPath(environment: ["DARKROOM_AUTOMATION": ""]) == nil)
    #expect(AutomationChannel.socketPath(environment: ["DARKROOM_AUTOMATION": "/tmp/x/s"]) == "/tmp/x/s")
    // a relative path would land wherever the app was started
    #expect(AutomationChannel.socketPath(environment: ["DARKROOM_AUTOMATION": "s"]) == nil)
  }

  @Test func answersACommandAsJSONLines() throws {
    let dir = Self.directory()
    let channel = try AutomationChannel(path: dir + "/s", handler: Self.echo())
    defer { channel.stop() }
    let reply = try AutomationChannel.send(#"{"cmd":"state","n":2,"on":true,"name":"exposure"}"#, to: dir + "/s")
    let object = try #require(JSONValue.parse(reply)?.object)
    #expect(object["ok"] == .bool(true))
    #expect(object["command"] == .string("state"))
    let args = try #require(object["args"]?.object)
    #expect(args["n"] == .number(2))
    #expect(args["on"] == .bool(true))
    #expect(args["name"] == .string("exposure"))
    // and several on one connection
    let two = try AutomationChannel.send(#"{"cmd":"a"}"# + "\n" + #"{"cmd":"fail"}"#, to: dir + "/s")
    let lines = two.split(separator: "\n").map(String.init)
    #expect(lines.count == 2)
    #expect(JSONValue.parse(lines[1])?.object?["ok"] == .bool(false))
    #expect(JSONValue.parse(lines[1])?.object?["error"] == .string("asked to fail"))
  }

  @Test func refusesWhatIsNotJSON() throws {
    let dir = Self.directory()
    let channel = try AutomationChannel(path: dir + "/s", handler: Self.echo())
    defer { channel.stop() }
    let reply = try #require(JSONValue.parse(try AutomationChannel.send("open /etc/passwd", to: dir + "/s"))?.object)
    #expect(reply["ok"] == .bool(false))
    let noCommand = try #require(JSONValue.parse(try AutomationChannel.send(#"{"path":"x"}"#, to: dir + "/s"))?.object)
    #expect(noCommand["ok"] == .bool(false))
  }

  @Test func listensOnlyInAPrivateDirectory() throws {
    let open = Self.directory(mode: 0o755)
    #expect(throws: AutomationChannel.Failure.self) {
      try AutomationChannel(path: open + "/s", handler: Self.echo())
    }
    let groupWritable = Self.directory(mode: 0o770)
    #expect(throws: AutomationChannel.Failure.self) {
      try AutomationChannel(path: groupWritable + "/s", handler: Self.echo())
    }
    // a link to a private directory is not one: whoever owns the link's
    // directory could point it elsewhere
    let target = Self.directory()
    let link = "/tmp/dk-link-\(getpid())-\(UInt32.random(in: 0...UInt32.max))"
    #expect(symlink(target, link) == 0)
    #expect(throws: AutomationChannel.Failure.self) {
      try AutomationChannel(path: link + "/s", handler: Self.echo())
    }
  }

  @Test func makesTheDirectoryPrivateAndTheSocketOwnerOnly() throws {
    let parent = Self.directory()
    let dir = parent + "/new"
    let channel = try AutomationChannel(path: dir + "/s", handler: Self.echo())
    defer { channel.stop() }
    var st = stat()
    #expect(lstat(dir, &st) == 0)
    #expect(st.st_mode & 0o777 == 0o700)
    #expect(st.st_uid == getuid())
    #expect(lstat(dir + "/s", &st) == 0)
    #expect(st.st_mode & S_IFMT == S_IFSOCK)
    #expect(st.st_mode & 0o077 == 0)
  }

  @Test func replacesAStaleSocketButNotAFile() throws {
    let dir = Self.directory()
    let first = try AutomationChannel(path: dir + "/s", handler: Self.echo())
    // a crash leaves the socket file behind
    first.stopListening()
    let second = try AutomationChannel(path: dir + "/s", handler: Self.echo())
    second.stop()
    #expect(FileManager.default.createFile(atPath: dir + "/f", contents: Data("keep".utf8)))
    #expect(throws: AutomationChannel.Failure.self) {
      try AutomationChannel(path: dir + "/f", handler: Self.echo())
    }
    #expect(FileManager.default.contents(atPath: dir + "/f") == Data("keep".utf8))
  }

  @Test func removesTheSocketWhenStopped() throws {
    let dir = Self.directory()
    let channel = try AutomationChannel(path: dir + "/s", handler: Self.echo())
    channel.stop()
    #expect(!FileManager.default.fileExists(atPath: dir + "/s"))
    #expect(throws: (any Error).self) { try AutomationChannel.send(#"{"cmd":"state"}"#, to: dir + "/s") }
  }

  @Test func aSlowCommandHoldsOnlyItsOwnConnection() async throws {
    let dir = Self.directory()
    let channel = try AutomationChannel(path: dir + "/s", handler: { request in
      if request.command == "slow" { try? await Task.sleep(for: .seconds(1)) }
      return .success([:])
    })
    defer { channel.stop() }
    let path = dir + "/s"
    let slow = Task.detached { try AutomationChannel.send(#"{"cmd":"slow"}"#, to: path) }
    try await Task.sleep(for: .milliseconds(100))
    let clock = ContinuousClock()
    let start = clock.now
    _ = try AutomationChannel.send(#"{"cmd":"quick"}"#, to: path)
    #expect(clock.now - start < .milliseconds(500))
    _ = try await slow.value
  }

  @Test func jsonRoundTrips() throws {
    let value = JSONValue.object(["a": .array([.number(1.5), .null, .bool(false)]), "b": .string("é\n\"")])
    #expect(JSONValue.parse(value.text) == value)
  }
}
