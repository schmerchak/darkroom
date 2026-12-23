import Foundation
import Testing
@testable import DarktableKit

/// what a scrolled list's rows put off, on a clock the tests move
@MainActor
struct ScrollPauseTests {
  @MainActor final class Run {
    var now = Duration.zero
    private(set) var pause: ScrollPause!

    init() {
      pause = ScrollPause(rest: .milliseconds(100), apart: .milliseconds(10), time: .init(now: { self.now }) { due in
        while self.now < due, !Task.isCancelled { await Task.yield() }
      })
    }

    func pass(_ milliseconds: Int, each: () -> Void = {}) async {
      for _ in 0..<milliseconds {
        now += .milliseconds(1)
        each()
        for _ in 0..<20 { await Task.yield() }
      }
    }
  }

  @Test func aListIsMovingUntilItHasRested() async {
    let run = Run()
    #expect(!run.pause.moving)
    run.pause.moved()
    await run.pass(99)
    #expect(run.pause.moving)
    await run.pass(1)
    #expect(!run.pause.moving)
  }

  @Test func rowsWaitForTheRestThenTakeTurns() async {
    let run = Run()
    var done: [Duration] = []
    run.pause.moved()
    let rows = (0..<3).map { _ in Task { if await run.pause.rested() { done.append(run.now) } } }
    await run.pass(50) { run.pause.moved() }
    #expect(done.isEmpty)
    await run.pass(200)
    for row in rows { await row.value }
    #expect(done == [.milliseconds(150), .milliseconds(160), .milliseconds(170)])
  }

  @Test func scrollingOnStopsTheRowsStillWaiting() async {
    let run = Run()
    var done = 0
    run.pause.moved()
    let rows = (0..<3).map { _ in Task { if await run.pause.rested() { done += 1 } } }
    await run.pass(105)
    #expect(done == 1)
    await run.pass(300) { run.pause.moved() }
    #expect(done == 1)
    await run.pass(200)
    for row in rows { await row.value }
    #expect(done == 3)
  }

  @Test func aRowThatLeftDoesNothing() async {
    let run = Run()
    run.pause.moved()
    let row = Task { await run.pause.rested() }
    await run.pass(10)
    row.cancel()
    #expect(await row.value == false)
  }
}
