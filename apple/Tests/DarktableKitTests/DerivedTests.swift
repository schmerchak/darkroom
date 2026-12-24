import Foundation
import Observation
import Testing
@testable import DarktableKit

/// a value computed from observable state that its readers observe instead
/// of the state: the Adjust panel's layout, which an exposure drag must not
/// redraw (F73)
@MainActor
struct DerivedTests {
  @MainActor @Observable
  final class Source {
    var a = 1
    var b = 2
  }

  /// set from the change handler, which may run on any thread
  final class Flag: @unchecked Sendable {
    var on = false
  }

  /// waits for the main actor to run the refresh an edit scheduled
  private func settle(until done: () -> Bool = { false }) async {
    for _ in 0..<50 where !done() {
      try? await Task.sleep(for: .milliseconds(2))
    }
  }

  @Test func followsItsInputs() async {
    let s = Source()
    let d = Derived { s.a + s.b }
    #expect(d.value == 3)
    s.a = 5
    await settle { d.value == 7 }
    #expect(d.value == 7)
    // still watching after a refresh
    s.b = 10
    await settle { d.value == 15 }
    #expect(d.value == 15)
  }

  // the point of it: an edit that leaves the outcome as it was reaches no
  // reader, as a slider's drag must not redraw the rows around it
  @Test func anUnchangedOutcomeNotifiesNoOne() async {
    let s = Source()
    let d = Derived { s.a > 0 }
    let flag = Flag()
    withObservationTracking { _ = d.value } onChange: { flag.on = true }
    var notified: Bool { flag.on }
    for v in 2...20 { s.a = v }
    await settle()
    #expect(!notified)
    #expect(d.value)
    s.a = -1
    await settle { notified }
    #expect(notified)
    #expect(!d.value)
  }

  // paused, it reads nothing and keeps its last value; resumed, it catches
  // up. the Adjust panel's layout pauses while the panel is closed (F74)
  @Test func pausedItWatchesOnlyWhetherItIsPaused() async {
    let s = Source()
    var computed = 0
    let d = Derived(while: { s.b > 0 }) { computed += 1; return s.a }
    #expect(d.value == 1)
    s.b = 0
    await settle()
    let before = computed
    for v in 2...10 { s.a = v }
    await settle()
    #expect(computed == before)
    #expect(d.value == 1)
    s.b = 1
    await settle { d.value == 10 }
    #expect(d.value == 10)
  }

  // a photo's settings and their layout change in one update
  @Test func refreshedAtOnceItIsComputedOnce() async {
    let s = Source()
    var computed = 0
    let d = Derived { computed += 1; return s.a }
    for v in 2...4 {
      s.a = v
      d.refresh()
      #expect(d.value == v)
    }
    let before = computed
    await settle()
    #expect(computed == before)
    // one watch is left, not one per refresh
    s.a = 9
    await settle { d.value == 9 }
    await settle()
    #expect(d.value == 9)
    #expect(computed == before + 1)
  }

  // a pane out of sight takes the photo later than the one shown
  @Test func putOffItWaits() async {
    let s = Source()
    let d = Derived { s.a }
    s.a = 2
    d.refresh(after: .milliseconds(100))
    s.a = 3
    try? await Task.sleep(for: .milliseconds(20))
    #expect(d.value == 1)
    await settle { d.value == 3 }
    try? await Task.sleep(for: .milliseconds(100))
    #expect(d.value == 3)
    s.a = 4
    await settle { d.value == 4 }
    #expect(d.value == 4)
  }

  // a drag's edits, one a display frame, do not each compute it again
  @Test func editsCloseTogetherAreComputedTogether() async {
    let s = Source()
    var computed = 0
    let d = Derived(every: .milliseconds(200)) { computed += 1; return s.a }
    let before = computed
    try? await Task.sleep(for: .milliseconds(250))
    // the first after a rest at once
    s.a = 2
    await settle { d.value == 2 }
    #expect(computed == before + 1)
    let start = ContinuousClock.now
    for v in 3...12 {
      s.a = v
      try? await Task.sleep(for: .milliseconds(2))
    }
    // the last of them is not lost. the limit starts here: among the whole
    // suite the edits alone can wait seconds for the main actor
    let edited = ContinuousClock.now
    while d.value != 12, ContinuousClock.now - edited < .seconds(30) {
      try? await Task.sleep(for: .milliseconds(5))
    }
    #expect(d.value == 12)
    // once every 200 ms at most, however long the edits took
    let periods = Int((ContinuousClock.now - start) / .milliseconds(200))
    #expect(computed <= before + 1 + periods + 1)
  }
}
