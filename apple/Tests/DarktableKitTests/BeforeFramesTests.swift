import Testing
@testable import DarktableKit

/// Before/After pressed at any moment of the photo's first render
struct BeforeFramesTests {
  /// the canvas, and what the window does with each answer. a frame in lower
  /// case is a zoomed region
  final class Canvas {
    var before = BeforeFrames<String> { $0 == $0.uppercased() }
    var has = ["E"], geometry: UInt64 = 1
    var asked = 0

    func press() {
      if before.shown {
        if let edit = before.end(has) { has = edit }
      } else if let frames = before.show(over: has, geometry: geometry) { has = frames }
    }
    func ready(at generation: UInt64) {
      switch before.ready(at: generation, edit: has) {
      case .show(let frames): has = frames
      case .render: asked += 1
      case .nothing: break
      }
    }
    func arrives(_ frame: String, at generation: UInt64) {
      if before.arrived(frame, generation: generation, edit: has) { has = [frame] }
    }
    func edited(_ frame: String) { if !before.takes(edited: frame) { has = [frame] } }
  }

  let canvas = Canvas()

  // pressed three times before its first frame: that came while the edit was
  // asked back, and the loop makes no other for the same view
  @Test func aFrameThatCameTooLateIsShownTheNextTime() {
    canvas.press()
    canvas.ready(at: 5)
    #expect(canvas.asked == 1 && canvas.has == ["E"])
    canvas.press()
    canvas.arrives("B", at: 5)
    #expect(canvas.has == ["E"] && !canvas.before.onCanvas)
    canvas.press()
    #expect(canvas.has == ["B"] && canvas.before.onCanvas && canvas.before.hasRendered(5) && !canvas.before.hasRendered(6))
    canvas.ready(at: 5)
    #expect(canvas.asked == 1)
    canvas.press()
    #expect(canvas.has == ["E"] && !canvas.before.shown && !canvas.before.onCanvas)
  }

  // the frames kept are not cropped as the edit is now, but its session finds
  // nothing to change
  @Test func aFrameKeptIsShownOnceItsSessionIsReady() {
    canvas.press()
    canvas.press()
    canvas.arrives("B", at: 5)
    canvas.has = ["F", "f"]
    canvas.geometry = 2
    canvas.press()
    #expect(canvas.has == ["F", "f"] && canvas.before.shown)
    canvas.ready(at: 5)
    #expect(canvas.has == ["B"] && canvas.before.onCanvas && canvas.asked == 0)
    canvas.press()
    #expect(canvas.has == ["F", "f"])
  }

  // cropped, asked for and back again before the new crop was rendered
  @Test func framesOfAnotherCropAreNotShown() {
    canvas.press()
    canvas.arrives("B", at: 5)
    canvas.press()
    canvas.has = ["C"]
    canvas.geometry = 2
    for _ in 0..<3 { canvas.press() }
    #expect(canvas.has == ["C"])
    canvas.ready(at: 6)
    #expect(canvas.has == ["C"] && canvas.asked == 1)
  }

  @Test func askedBackBeforeItIsReadyItAsksForNothing() {
    canvas.press()
    canvas.press()
    canvas.ready(at: 5)
    #expect(canvas.asked == 0 && canvas.has == ["E"])
  }

  @Test func theEditGoesOnBeneathIt() {
    canvas.press()
    canvas.edited("F")
    #expect(canvas.has == ["F"])
    canvas.arrives("B", at: 5)
    canvas.edited("g")
    canvas.edited("h")
    #expect(canvas.has == ["B"])
    canvas.press()
    #expect(canvas.has == ["F", "h"])
  }

  @Test func whatCannotBeMadeLeavesTheEdit() {
    canvas.press()
    canvas.before.failed()
    #expect(!canvas.before.shown && canvas.has == ["E"])
  }
}
