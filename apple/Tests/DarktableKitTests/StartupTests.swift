import Foundation
import Testing
@testable import DarktableKit

/// darktable starts on a worker while the main thread draws the window, so
/// its startup must not change what other threads read: the environment
/// and the C locale. each test runs in a process of its own, the only way
/// to watch a first start
struct StartupTests {
  /// the environment, sorted, and the C locale of every category
  nonisolated static func processState() -> [String] {
    var state = ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }.sorted()
    state.append("locale=" + String(cString: setlocale(LC_ALL, nil)))
    return state
  }

  nonisolated static func configDirectory() -> String {
    Fixture.folder("dtengine-startup").path
  }

  @Test func startingOffTheMainThreadChangesNoProcessState() async {
    await #expect(processExitsWith: .success) {
      let config = StartupTests.configDirectory()
      await MainActor.run { Engine.prepare(configDirectory: config) }
      let before = StartupTests.processState()
      let started = await Task.detached {
        #expect(pthread_main_np() == 0)
        return (try? Engine(root: Fixture.repo.appending(path: "build").path,
                            configDirectory: config, library: ":memory:")) != nil
      }.value
      #expect(started)
      #expect(StartupTests.processState() == before)
    }
  }

  /// Engine.start prepares on the main thread and starts darktable off it:
  /// the main actor keeps running meanwhile
  @Test func startLeavesTheMainActorFree() async {
    await #expect(processExitsWith: .success) {
      let config = StartupTests.configDirectory()
      let clock = ContinuousClock()
      let begun = clock.now
      let beats = Task { @MainActor in
        var worst = Duration.zero
        var last = clock.now
        while !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(5))
          worst = max(worst, clock.now - last)
          last = clock.now
        }
        return worst
      }
      let engine = try? await Engine.start(root: Fixture.repo.appending(path: "build").path,
                                           configDirectory: config, library: ":memory:")
      let took = clock.now - begun
      beats.cancel()
      let worst = await beats.value
      #expect(engine != nil)
      // darktable takes over a second to start; the main actor never
      // waits more than a few frames
      #expect(took > .milliseconds(300))
      #expect(worst < .milliseconds(100), "main actor stalled \(worst)")
    }
  }

  /// a library that another process has locked says so, and who has it. process
  /// 1 always runs
  @Test func aLockedLibraryNamesTheProcessThatHasIt() async {
    await #expect(processExitsWith: .success) {
      let config = StartupTests.configDirectory()
      try "1".write(toFile: config + "/library.db.lock", atomically: true, encoding: .utf8)
      do {
        _ = try await Engine.start(root: Fixture.repo.appending(path: "build").path,
                                   configDirectory: config, library: config + "/library.db")
        Issue.record("it started")
      } catch { #expect((error as? LibraryInUse)?.process == 1) }
    }
  }

  /// after a crash: its number is another process' by now, or was never written
  @Test(arguments: ["1", ""]) func aLockLeftOverIsCleared(_ text: String) async {
    await #expect(processExitsWith: .success) { [text] in
      let config = StartupTests.configDirectory()
      for file in ["/library.db.lock", "/data.db.lock"] {
        try text.write(toFile: config + file, atomically: true, encoding: .utf8)
        // before this Mac started, and process 1 with it
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_500_000_000)], ofItemAtPath: config + file)
      }
      _ = try await Engine.start(root: Fixture.repo.appending(path: "build").path, configDirectory: config, library: config + "/library.db")
    }
  }

  @Test func aLockThatMayBeInUseIsNotLeftOver() throws {
    let file = emptyFolder("lock").appending(path: "library.db.lock").path
    for text in ["", "1", "\(getpid())"] {
      try text.write(toFile: file, atomically: true, encoding: .utf8)
      #expect(!LibraryLock.isLeftOver(file), "\(text)")
    }
  }
}
