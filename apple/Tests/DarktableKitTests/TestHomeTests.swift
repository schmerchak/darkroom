import Foundation
import Testing
@testable import DarktableKit

struct TestHomeTests {
  func home(_ environment: [String: String]) -> TestHome { .of(environment, user: "/Users/me", temporary: "/tmp/t") }

  @Test func aNormalLaunchKeepsTheUsersHome() {
    #expect(home([:]) == .asLaunched)
    #expect(home(["DARKROOM_OPEN": "/a.arw", "DARKROOM_AUTOMATION": ""]) == .asLaunched)
  }

  @Test(arguments: ["DARKROOM_AUTOMATION", "DARKROOM_BENCH"]) func aTestNeverDoes(_ mark: String) {
    #expect(home([mark: "/s"]) == .use("/tmp/t/darkroom-test-home"))
    #expect(home([mark: "/s", TestHome.variable: ""]) == .use("/tmp/t/darkroom-test-home"))
    #expect(home([mark: "/s", TestHome.variable: "/tmp/mine"]) == .asLaunched)
    for path in ["/Users/me", "/Users/me/", "/Users/you/../me"] {
      guard case .refuse = home([mark: "/s", TestHome.variable: path]) else { Issue.record("\(path) was taken"); continue }
    }
  }

  @Test func itHasTheUsersFilmDataAndNothingElse() throws {
    let user = Fixture.scratch.appending(path: "user-\(UUID())"), test = Fixture.scratch.appending(path: "home-\(UUID())")
    let film = user.appending(path: TestHome.support + "/darktable/spektrafilm/packs")
    try FileManager.default.createDirectory(at: film, withIntermediateDirectories: true)
    try Data("a".utf8).write(to: film.appending(path: "pack.json"))
    try Data("b".utf8).write(to: user.appending(path: TestHome.support + "/library.db"))
    for _ in 0..<2 { try TestHome.prepare(test.path, from: user.path) }
    let copy = test.appending(path: TestHome.support)
    #expect(try Data(contentsOf: copy.appending(path: "darktable/spektrafilm/packs/pack.json")) == Data("a".utf8))
    #expect(!FileManager.default.fileExists(atPath: copy.appending(path: "library.db").path))
    // a user without it
    try TestHome.prepare(test.path + "2", from: "/nowhere")
  }
}
