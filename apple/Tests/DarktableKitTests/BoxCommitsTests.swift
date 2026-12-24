import Testing
@testable import DarktableKit

/// a crop box that is still on its way when something else changes the crop
@MainActor struct BoxCommitsTests {
  // moved, then turned with X before the engine had worked the box out
  @Test func aBoxSentBeforeAnotherChangeIsNotWanted() {
    var boxes = BoxCommits()
    #expect(!boxes.hasWanted)
    let a = boxes.begin(), b = boxes.begin()
    #expect(boxes.isWanted(a) && boxes.isWanted(b) && !boxes.isLast(a) && boxes.isLast(b) && boxes.hasWanted)
    boxes.overtake()
    #expect(!boxes.isWanted(a) && !boxes.isWanted(b) && !boxes.hasWanted)
    let c = boxes.begin()
    #expect(boxes.isWanted(c) && boxes.hasWanted && !boxes.isWanted(b))
  }

  final class Timers {
    var fire: [@MainActor () -> Void] = []
  }

  // an arrow key, then a drag before the keys' delay is over: the timer
  // comes in the middle of it
  @Test func whatIsDoneSoonerIsNotDoneAgainByItsTimer() {
    let timers = Timers(), work = DelayedWork { timers.fire.append($0) }
    var done: [Int] = []
    work.after { done.append(1) }
    #expect(work.isPending)
    work.now()
    #expect(done == [1] && !work.isPending)
    timers.fire[0]()
    work.now()
    #expect(done == [1])
    // the first's timer does not hurry the second
    work.after { done.append(2) }
    timers.fire[0]()
    #expect(done == [1])
    work.after { done.append(3) }
    timers.fire[1]()
    #expect(done == [1])
    timers.fire[2]()
    #expect(done == [1, 3])
    work.after { done.append(4) }
    work.cancel()
    timers.fire[3]()
    #expect(done == [1, 3] && !work.isPending)
  }

  @Test func whatIsPutOffByTheWorkItselfStays() {
    let work = DelayedWork { _ in }
    work.after { work.after {} }
    work.now()
    #expect(work.isPending)
  }
}
