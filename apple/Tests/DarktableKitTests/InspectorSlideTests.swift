import Testing
@testable import DarktableKit

struct InspectorSlideTests {
  private let t = ContinuousClock.now

  // a show 0.1 s after a hide waits for the hide's end, then slides
  @Test func aChangeDuringASlideWaitsForItsEnd() {
    var slide = InspectorSlide()
    let answers = [
      slide.start(at: t),
      slide.start(at: t + .milliseconds(100)),
      slide.ended(shown: false, going: false),
      slide.start(at: t + .milliseconds(300)),
    ]
    #expect(answers == [true, false, true, true])
  }

  // its edge dragged closed is not the end of a slide
  @Test func aDragIsNotASlidesEnd() {
    var slide = InspectorSlide()
    let answers = [
      slide.ended(shown: false, going: true),
      slide.start(at: t),
      slide.ended(shown: false, going: true),
      slide.ended(shown: true, going: true),
      slide.ended(shown: true, going: true),
    ]
    #expect(answers == [false, true, false, true, false])
  }

  // an end never told does not keep the inspector where it is
  @Test func aSlideWithoutAnEndIsGivenUp() {
    var slide = InspectorSlide()
    let answers = [
      slide.start(at: t),
      slide.start(at: t + InspectorSlide.limit),
    ]
    #expect(answers == [true, true])
  }
}
