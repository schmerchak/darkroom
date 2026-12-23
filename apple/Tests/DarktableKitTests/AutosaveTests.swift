import Foundation
import Testing
@testable import DarktableKit

/// when an edit is saved, on a clock the tests move
@MainActor
struct AutosaveTests {
  @MainActor final class Run {
    var now = Duration.zero
    var saves: [Duration] = []
    /// how long a save takes
    var saving = Duration.zero
    var finished = 0
    private(set) var autosave: Autosave!

    init() {
      let sleep: @MainActor (Duration) async -> Void = { due in
        while self.now < due, !Task.isCancelled { await Task.yield() }
      }
      autosave = Autosave(quiet: .seconds(1), longest: .seconds(10), time: .init(now: { self.now }, sleep: sleep)) {
        self.saves.append(self.now)
        await sleep(self.now + self.saving)
        self.finished += 1
      }
    }

    /// move the clock in steps of 100 ms, `each` called at every one
    func pass(_ time: Duration, each: () -> Void = {}) async {
      let end = now + time
      while now < end {
        now += .milliseconds(100)
        each()
        for _ in 0..<20 { await Task.yield() }
      }
    }
  }

  @Test func savesOnceASecondAfterTheLastChange() async {
    let run = Run()
    await run.pass(.seconds(3))
    #expect(run.saves.isEmpty)
    await run.pass(.seconds(2)) { run.autosave.changed() }
    await run.pass(.seconds(20))
    #expect(run.saves == [.seconds(6)])
  }

  @Test func continuousEditingIsSavedEveryTenSecondsBetweenDrags() async {
    let run = Run()
    // one drag, past the ten seconds: it is not interrupted
    run.autosave.dragging(true)
    await run.pass(.seconds(12)) { run.autosave.changed() }
    #expect(run.saves.isEmpty)
    // the gap is far shorter than the second
    run.autosave.dragging(false)
    await run.pass(.milliseconds(200))
    run.autosave.dragging(true)
    #expect(run.saves == [.milliseconds(12100)])
    // edits without a drag, such as arrow keys, never a second apart
    run.autosave.dragging(false)
    await run.pass(.seconds(22)) { run.autosave.changed() }
    #expect(run.saves.count == 3)
  }

  @Test func aPauseInADragIsSaved() async {
    let run = Run()
    run.autosave.dragging(true)
    run.autosave.changed()
    await run.pass(.seconds(2))
    #expect(run.saves == [.seconds(1)])
  }

  @Test func leavingTheAppSavesAtOnce() async {
    let run = Run()
    run.autosave.now()
    await run.pass(.seconds(2))
    #expect(run.saves.isEmpty)
    run.autosave.changed()
    await run.pass(.milliseconds(100))
    run.autosave.now()
    await run.pass(.seconds(3))
    #expect(run.saves == [.milliseconds(2200)])
  }

  @Test func aChangeDuringASaveIsSavedAfterIt() async {
    let run = Run()
    run.saving = .milliseconds(500)
    run.autosave.changed()
    await run.pass(.milliseconds(1200))
    #expect(run.saves == [.seconds(1)] && run.finished == 0)
    run.autosave.changed()
    await run.pass(.seconds(4))
    #expect(run.saves == [.seconds(1), .milliseconds(2200)])
  }

  @Test func stoppingWaitsForASaveAndStartsNone() async {
    let run = Run()
    run.saving = .milliseconds(500)
    run.autosave.changed()
    await run.pass(.milliseconds(1200))
    #expect(run.saves.count == 1 && run.finished == 0)
    let stopping = Task { await run.autosave.stop() }
    await run.pass(.seconds(1))
    await stopping.value
    #expect(run.finished == 1)
    run.autosave.changed()
    await run.pass(.seconds(3))
    #expect(run.saves.count == 1)
  }
}
