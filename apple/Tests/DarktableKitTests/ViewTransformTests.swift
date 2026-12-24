import Testing
@testable import DarktableKit

/// spektrafilm replaces the view transforms: switching one on switches the
/// other kind off, and switching spektrafilm off brings back what it replaced
struct ViewTransformTests {
  typealias VT = ViewTransforms

  @Test func turningSpektrafilmOnTurnsOffWhatIsOnAndRemembersIt() {
    let s = VT.switching("spektrafilm", on: true,
                         enabled: ["sigmoid": true, "filmicrgb": false, "agx": false, "spektrafilm": false],
                         remembered: [])
    #expect(s.others == ["sigmoid": false])
    #expect(s.remembered == ["sigmoid"])
  }

  @Test func turningSpektrafilmOffBringsBackWhatItReplaced() {
    let s = VT.switching("spektrafilm", on: false,
                         enabled: ["sigmoid": false, "agx": false, "spektrafilm": true],
                         remembered: ["agx"])
    #expect(s.others == ["agx": true])
    #expect(s.remembered == [])
  }

  @Test func withNothingReplacedNothingComesBack() {
    let on = VT.switching("spektrafilm", on: true, enabled: ["sigmoid": false, "spektrafilm": false],
                          remembered: [])
    #expect(on.others.isEmpty && on.remembered.isEmpty)
    let off = VT.switching("spektrafilm", on: false, enabled: ["sigmoid": false, "spektrafilm": true],
                           remembered: [])
    #expect(off.others.isEmpty)
  }

  @Test func aViewTransformTurnedOnTurnsSpektrafilmOffAndForgets() {
    let s = VT.switching("filmicrgb", on: true, enabled: ["filmicrgb": false, "spektrafilm": true],
                         remembered: ["sigmoid"])
    #expect(s.others == ["spektrafilm": false])
    // filmic is the view transform now: turning spektrafilm on again
    // replaces it, and nothing else comes back
    #expect(s.remembered == [])
  }

  @Test func otherSwitchesChangeNothing() {
    let enabled = ["sigmoid": true, "spektrafilm": false]
    // a view transform while spektrafilm is off, or turned off
    #expect(VT.switching("agx", on: true, enabled: enabled, remembered: ["x"]).others.isEmpty)
    #expect(VT.switching("sigmoid", on: false, enabled: enabled, remembered: ["x"]).remembered == ["x"])
    // another module, and a module already in the state asked for
    #expect(VT.switching("exposure", on: true, enabled: enabled, remembered: []).others.isEmpty)
    #expect(VT.switching("sigmoid", on: true, enabled: ["sigmoid": true, "spektrafilm": true],
                         remembered: []).others.isEmpty)
  }

  // with no film data spektrafilm renders nothing a view transform should
  // give way to, so it waits for the pack (user, 2026-12-22)
  @Test func withoutFilmDataSpektrafilmLeavesTheViewTransformOn() {
    let s = VT.switching("spektrafilm", on: true, enabled: ["sigmoid": true, "spektrafilm": false],
                         remembered: [], filmUsable: false)
    #expect(s.others.isEmpty && s.remembered.isEmpty)
  }

  @Test func theFilmDataArrivingCompletesTheSwitch() {
    let on = VT.filmArrived(enabled: ["sigmoid": true, "agx": false, "spektrafilm": true])
    #expect(on.others == ["sigmoid": false])
    #expect(on.remembered == ["sigmoid"])
    // spektrafilm off by then: nothing to replace
    let off = VT.filmArrived(enabled: ["sigmoid": true, "spektrafilm": false])
    #expect(off.others.isEmpty && off.remembered.isEmpty)
  }

  /// what film replaced, read from an edit's history: "+sigmoid" on, "-" off
  func replaced(_ steps: String...) -> [String] {
    VT.replaced(in: steps.map {
      HistoryItem(op: String($0.dropFirst()), instance: 0, enabled: $0.hasPrefix("+"), hash: "")
    })
  }

  @Test func theHistoryTellsWhatFilmReplaced() {
    #expect(replaced("+sigmoid", "+exposure", "+spektrafilm", "-sigmoid", "+spektrafilm", "+exposure") == ["sigmoid"])
    // the photo's own, not the workflow's
    #expect(replaced("+sigmoid", "-sigmoid", "+agx", "+spektrafilm", "-agx") == ["agx"])
    // the last time film went on
    #expect(replaced("+sigmoid", "+spektrafilm", "-sigmoid", "+agx", "-spektrafilm", "+spektrafilm", "-agx") == ["agx"])
    // none was on: none comes back, as when film goes off at once
    #expect(replaced("+sigmoid", "-sigmoid", "+spektrafilm").isEmpty)
    #expect(replaced("+exposure", "+spektrafilm").isEmpty)
    // still on beside film, or on again since
    #expect(replaced("+sigmoid", "+spektrafilm").isEmpty)
    #expect(replaced("+sigmoid", "+spektrafilm", "-sigmoid", "+sigmoid").isEmpty)
    // film is off
    #expect(replaced("+sigmoid", "+spektrafilm", "-sigmoid", "-spektrafilm", "+sigmoid").isEmpty)
    #expect(replaced("-sigmoid").isEmpty)
  }

  // a history compressed in darktable has each module's last state only: what
  // is off there was on once, and the last to go off is the one replaced
  @Test func aCompressedHistoryTellsItToo() {
    #expect(replaced("+exposure", "+spektrafilm", "-sigmoid") == ["sigmoid"])
    #expect(replaced("-sigmoid", "-filmicrgb", "+spektrafilm") == ["filmicrgb"])
  }

  /// the edit as another launch finds it
  @Test @MainActor func filmGoesOffAfterAnotherLaunch() throws {
    let raw = Fixture.raw
    do {
      let session = try #require(Fixture.engine.open(path: raw))
      #expect(session.isEnabled(op: "sigmoid") == true)
      #expect(session.setEnabled(op: "spektrafilm", true) && session.setEnabled(op: "sigmoid", false) && session.save())
    }
    let session = try #require(Fixture.engine.open(path: raw))
    #expect(VT.replaced(in: session.history) == ["sigmoid"])
  }
}
