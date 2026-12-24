import Foundation
import Testing
@testable import DarktableKit

/// controls that go away, or whose photo changes, while they are held or
/// typed in
@MainActor
struct HeldControlsTests {
  /// the steps of undo as they open and close, and what the settings get
  private final class Log {
    var steps: [String] = []
    var set: [Double] = []
  }
  private let log = Log()
  private let controls: HeldControls

  init() {
    controls = HeldControls(began: { [log] in log.steps.append("open") },
                            ended: { [log] in log.steps.append($0 ? "canceled" : "closed") })
  }

  /// as a slider's view does on each move
  private func move(_ slider: SliderHold, to value: Double) { if slider.takes { log.set.append(value) } }

  @Test func aDragIsOneStep() {
    let slider = SliderHold()
    slider.pressed(in: controls)
    move(slider, to: 1)
    move(slider, to: 2)
    slider.released()
    slider.released()
    #expect(log.steps == ["open", "closed"])
    #expect(log.set == [1, 2])
  }

  @Test func aDragDoesNotReachTheNextPhoto() {
    let slider = SliderHold()
    slider.pressed(in: controls)
    move(slider, to: 1)
    controls.photoChanged()
    move(slider, to: 2)
    // nothing of the next photo's undo closes with it
    slider.released()
    #expect(log.set == [1])
    #expect(log.steps == ["open"])
    // the next press counts
    slider.pressed(in: controls)
    move(slider, to: 3)
    slider.released()
    #expect(log.set == [1, 3])
    #expect(log.steps == ["open", "open", "closed"])
  }

  @Test func aSliderThatGoesAwayClosesItsStep() {
    var slider: SliderHold? = SliderHold()
    slider?.pressed(in: controls)
    slider = nil
    #expect(log.steps == ["open", "closed"])
  }

  @Test func aNewPressClosesOneNeverReleased() {
    let lost = SliderHold(), next = SliderHold()
    lost.pressed(in: controls)
    next.pressed(in: controls)
    lost.released()
    #expect(log.steps == ["open", "closed", "open"])
    next.released()
    #expect(log.steps == ["open", "closed", "open", "closed"])
  }

  @Test func aPressTakenBackLeavesNoStep() {
    let hold = controls.hold()
    hold.cancel()
    hold.end()
    #expect(log.steps == ["open", "canceled"])
    // not the next photo's
    let old = controls.hold()
    controls.photoChanged()
    old.cancel()
    #expect(log.steps == ["open", "canceled", "open"])
  }

  @Test func theSpanStaysWhileHeld() {
    let range = SliderRange(everyday: -150...150, limits: -521...541)
    let slider = SliderHold()
    slider.pressed(in: controls, span: range.span(showing: 400))
    // dragged back a little: the span as the view asks for it
    #expect((slider.span ?? range.span(showing: 390)) == -150...400)
    slider.released()
    #expect((slider.span ?? range.span(showing: 390)) == -150...390)
  }

  // MARK: typed

  private let format = ValueFormat(fractionLength: 0, locale: Locale(identifier: "en_US"))

  @Test func aNumberHeldToTheLimitIsShownAsSet() {
    let number = TypedNumber()
    var value = 100.0
    let commit = { (typed: Double) in value = min(typed, 100); return true }
    #expect(number.shown(over: value, format: format, commit: commit) == "100")
    number.type("500", in: controls)
    #expect(number.shown(over: value, format: format, commit: commit) == "500")
    #expect(number.commit())
    // the value did not change: nothing else says that the typing is over
    #expect(number.shown(over: value, format: format, commit: commit) == "100")
  }

  @Test func aNumberNotTakenIsRefused() {
    let number = TypedNumber()
    _ = number.shown(over: 5, format: format) { [log] in log.set.append($0); return $0 < 10 }
    number.type("x", in: controls)
    #expect(!number.commit())
    number.type("50", in: controls)
    #expect(!number.commit())
    #expect(number.text == nil)
    // the text it showed is no edit
    number.type("5", in: controls)
    #expect(number.commit())
    #expect(log.set == [50])
  }

  @Test func aNumberBeingTypedIsSetBeforeThePhotoChanges() {
    let number = TypedNumber()
    var photo = 1
    var set: [Int: Double] = [:]
    let commit = { (typed: Double) in set[photo] = typed; return true }
    _ = number.shown(over: 5, format: format, commit: commit)
    number.type("7", in: controls)
    #expect(controls.finishTyping())
    controls.photoChanged()
    photo = 2
    // Return, or the focus that goes, after the change
    #expect(number.commit())
    #expect(set == [1: 7])
    #expect(!controls.finishTyping())
  }

  @Test func aNumberTypedWhileThePhotoOpensIsDropped() {
    let number = TypedNumber()
    _ = number.shown(over: 5, format: format) { [log] in log.set.append($0); return true }
    controls.photoChanged()
    number.type("7", in: controls)
    controls.photoChanged()
    #expect(number.commit())
    #expect(log.set.isEmpty)
  }

  @Test func aFieldThatIsGoneSetsNothing() {
    var number: TypedNumber? = TypedNumber()
    _ = number?.shown(over: 5, format: format) { [log] in log.set.append($0); return true }
    number?.type("7", in: controls)
    number = nil
    #expect(!controls.finishTyping())
    #expect(log.set.isEmpty)
  }
}
