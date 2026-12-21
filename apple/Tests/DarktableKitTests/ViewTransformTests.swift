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
}
