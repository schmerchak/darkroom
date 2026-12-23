import Testing
@testable import DarktableKit

@MainActor
struct OpenQueueTests {
  @MainActor final class Log {
    var lines: [String] = []
    var running = 0
    var overlapped = false
  }

  /// what one open does: noted as it starts and ends, `ms` in between
  static func open(_ name: String, ms: Int, _ log: Log) -> @MainActor (@escaping @MainActor () -> Bool) async -> Void {
    { latest in
      log.running += 1
      if log.running > 1 { log.overlapped = true }
      log.lines.append("\(name) start \(latest())")
      try? await Task.sleep(for: .milliseconds(ms))
      log.lines.append("\(name) end \(latest())")
      log.running -= 1
    }
  }

  @Test func theLastOpenAskedForWins() async {
    let queue = OpenQueue()
    let log = Log()
    // the first is in the engine, and slowest, as the others are asked for
    queue.enqueue(Self.open("a", ms: 80, log))
    try? await Task.sleep(for: .milliseconds(10))
    queue.enqueue(Self.open("b", ms: 5, log))
    queue.enqueue(Self.open("c", ms: 20, log))
    await queue.finished()
    // one at a time, in the order asked; only c is the latest at its end
    #expect(!log.overlapped)
    #expect(log.lines == ["a start true", "a end false", "b start false", "b end false", "c start true", "c end true"])
  }

  @Test func oneAskedForWhileAnotherFinishesStillRuns() async {
    let queue = OpenQueue()
    let log = Log()
    queue.enqueue(Self.open("a", ms: 5, log))
    await queue.finished()
    queue.enqueue(Self.open("b", ms: 5, log))
    await queue.finished()
    #expect(log.lines == ["a start true", "a end true", "b start true", "b end true"])
  }

  @Test func finishedWaitsForOnesAskedMeanwhile() async {
    let queue = OpenQueue()
    let log = Log()
    queue.enqueue { latest in
      log.lines.append("a")
      // asked for while a runs: finished() waits for it too
      queue.enqueue(Self.open("b", ms: 5, log))
    }
    await queue.finished()
    #expect(log.lines == ["a", "b start true", "b end true"])
  }
}
