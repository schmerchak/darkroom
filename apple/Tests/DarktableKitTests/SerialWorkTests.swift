import Testing
@testable import DarktableKit

@MainActor
struct SerialWorkTests {
  @Test func oneAfterAnotherAndFinishedWithTheLast() async {
    let line = SerialWork()
    var log: [String] = []
    #expect(!line.isRunning)
    await line.finished()
    for n in 1...3 {
      line.add {
        // counted until it is done
        log.append("\(n) of \(line.waiting)")
        await Task.yield()
        log.append("\(n) done")
        // asked for while the last one runs: waited for too
        if n == 3 { line.add { log.append("late of \(line.waiting)") } }
      }
    }
    #expect(line.waiting == 3 && line.isRunning && log.isEmpty)
    await line.finished()
    #expect(log == ["1 of 3", "1 done", "2 of 2", "2 done", "3 of 1", "3 done", "late of 1"])
    #expect(!line.isRunning)
  }
}
