import Foundation
import Testing
@testable import DarktableKit

/// what the inspector shows while photos open
@MainActor
struct PanelHoldTests {
  private let soon = Duration.milliseconds(60)

  @Test func nothingBeforeAPhotoIsAskedFor() {
    let hold = PanelHold(delay: soon)
    #expect(hold.shows(filled: false) == .nothing)
    #expect(hold.shows(filled: true) == .nothing)
    #expect(!hold.isWaiting)
  }

  @Test func theFirstPhotoStartsWithASkeleton() {
    let hold = PanelHold(delay: soon)
    hold.asked()
    #expect(hold.isWaiting)
    #expect(hold.shows(filled: false) == .skeleton)
    hold.arrived()
    // until every row is in
    #expect(hold.shows(filled: false) == .skeleton)
    #expect(hold.shows(filled: true) == .panel)
    #expect(!hold.isWaiting)
  }

  @Test func theLastPanelStaysThenGivesWay() async throws {
    let hold = PanelHold(delay: soon)
    hold.asked()
    hold.arrived()
    hold.asked()
    #expect(hold.isWaiting)
    #expect(hold.shows(filled: true) == .panel)
    // waited for, not timed: the other tests can hold the main actor up
    for _ in 0..<500 where hold.shows(filled: true) == .panel {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(hold.shows(filled: true) == .skeleton)
    // it does not come back for the next one asked for
    hold.asked()
    #expect(hold.shows(filled: true) == .skeleton)
    hold.arrived()
    #expect(hold.shows(filled: true) == .panel)
  }

  @Test func aQuickRunOfStepsKeepsThePanel() async throws {
    let hold = PanelHold(delay: .seconds(2))
    hold.asked()
    hold.arrived()
    for _ in 0..<12 {
      hold.asked()
      try await Task.sleep(for: .milliseconds(200))
      #expect(hold.shows(filled: true) == .panel)
    }
    hold.arrived()
    try await Task.sleep(for: .milliseconds(2200))
    #expect(hold.shows(filled: true) == .panel)
  }

  @Test func aPhotoThatCannotBeOpenedLeavesNoSkeleton() async throws {
    let hold = PanelHold(delay: soon)
    hold.asked()
    hold.failed()
    #expect(hold.shows(filled: false) == .nothing)
    hold.asked()
    #expect(hold.shows(filled: false) == .skeleton)
    hold.arrived()
    hold.asked()
    hold.failed()
    try await Task.sleep(for: soon * 3)
    #expect(hold.shows(filled: true) == .nothing)
    #expect(!hold.isWaiting)
  }
}
