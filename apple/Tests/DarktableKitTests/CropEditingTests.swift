import CoreGraphics
import Foundation
import Testing
@testable import DarktableKit

/// the largest difference of a channel between two frames of one size
private func largestDifference(_ a: Frame, _ b: Frame) -> Float {
  guard a.width == b.width, a.height == b.height else { return .infinity }
  var d: Float = 0
  for i in 0..<a.pixels.count where i % 4 != 3 { d = max(d, abs(a.pixels[i] - b.pixels[i])) }
  return d
}

private func near(_ a: CGRect, _ b: CGRect, within: Double) -> Bool {
  abs(a.minX - b.minX) <= within && abs(a.minY - b.minY) <= within
    && abs(a.maxX - b.maxX) <= within && abs(a.maxY - b.maxY) <= within
}

/// crop mode's engine side: while it is on, the canvas pipes render the
/// image uncropped, as darktable's do while crop has the focus
/// (crop.c:628-635), and frames say where the crop lies in it
@Suite(.serialized) @MainActor
struct CropEditingTests {
  private func cropped(_ s: EditSession) {
    s.batch {
      s.set(op: "crop", field: "cx", value: 0.2)
      s.set(op: "crop", field: "cy", value: 0.1)
      s.set(op: "crop", field: "cw", value: 0.7)
      s.set(op: "crop", field: "ch", value: 0.6)
    }
  }

  @Test func showsTheWholeImageWhileEditing() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 900, height: 600)
    let whole = try #require(s.render())
    #expect(whole.crop == nil)
    cropped(s)
    let crop = try #require(s.render())
    let w = Double(whole.region.imageWidth), h = Double(whole.region.imageHeight)
    #expect(abs(Double(crop.region.imageWidth) - 0.5 * w) < 4)
    #expect(abs(Double(crop.region.imageHeight) - 0.5 * h) < 4)
    let history = s.history

    s.setCropEditing(true)
    let editing = try #require(s.render())
    #expect(editing.region.imageWidth == whole.region.imageWidth)
    #expect(editing.region.imageHeight == whole.region.imageHeight)
    // the same pixels as before the crop
    #expect(largestDifference(editing, whole) < 1e-3)
    let frame = try #require(editing.crop)
    #expect(near(frame.bounds, CGRect(x: 0, y: 0, width: w, height: h), within: 0.5))
    #expect(near(frame.box, CGRect(x: 0.2 * w, y: 0.1 * h, width: 0.5 * w, height: 0.5 * h), within: 1))
    // the box is what the crop keeps
    #expect(abs(frame.box.width - Double(crop.region.imageWidth)) <= 1)
    #expect(abs(frame.box.height - Double(crop.region.imageHeight)) <= 1)
    #expect(editing.geometry != crop.geometry)

    // drafts too
    s.setDraft(0.25)
    let draft = try #require(s.render())
    #expect(draft.region.imageWidth == whole.region.imageWidth)
    #expect(draft.region.imageHeight == whole.region.imageHeight)
    #expect(draft.crop.map { near($0.box, frame.box, within: 1e-3) } == true)
    s.setDraft(1)

    // nothing written: no history item, the crop as it was
    #expect(s.history == history)
    #expect(s.get(op: "crop", field: "cx").map { abs($0 - 0.2) < 1e-6 } == true)

    s.setCropEditing(false)
    let after = try #require(s.render())
    #expect(after.crop == nil)
    #expect(after.region.imageWidth == crop.region.imageWidth)
    #expect(after.region.imageHeight == crop.region.imageHeight)
    #expect(largestDifference(after, crop) < 1e-3)
    #expect(after.geometry == crop.geometry)
    s.setDraft(0.25)
    let afterDraft = try #require(s.render())
    #expect(afterDraft.region.imageWidth == crop.region.imageWidth)
    #expect(afterDraft.crop == nil)
    #expect(s.history == history)
  }

  /// the box goes on through the modules after crop: framing adds a
  /// border, so the image lies inside the output
  @Test func theBoxGoesThroughTheModulesAfterCrop() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 900, height: 600)
    cropped(s)
    s.setEnabled(op: "borders", true)
    #expect(s.set(op: "borders", field: "size", value: 0.2))
    s.setCropEditing(true)
    let editing = try #require(s.render())
    let frame = try #require(editing.crop)
    let b = frame.bounds
    #expect(b.minX > 10 && b.minY > 10)
    #expect(b.maxX < Double(editing.region.imageWidth) - 10 && b.maxY < Double(editing.region.imageHeight) - 10)
    let expected = CGRect(x: b.minX + 0.2 * b.width, y: b.minY + 0.1 * b.height,
                          width: 0.5 * b.width, height: 0.5 * b.height)
    #expect(near(frame.box, expected, within: 1), "box \(frame.box), expected \(expected)")
  }

  /// a box drawn on the canvas goes back to crop's params: the inverse of
  /// Frame.crop, through framing's border too (crop.c _commit_box)
  @Test func aDrawnBoxGoesBackToTheParams() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 900, height: 600)
    #expect(s.cropParams(box: CGRect(x: 0, y: 0, width: 10, height: 10), ratio: (0, 0)) == nil)
    cropped(s)
    s.setEnabled(op: "borders", true)
    #expect(s.set(op: "borders", field: "size", value: 0.2))
    s.setCropEditing(true)
    let rendered = try #require(s.render())
    let frame = try #require(rendered.crop)
    // the box the params give comes back as those params
    let same = try #require(s.cropParams(box: frame.box, ratio: (0, 0)))
    for (k, v) in ["cx": 0.2, "cy": 0.1, "cw": 0.7, "ch": 0.6] {
      #expect(abs(same[k]! - v) < 1e-3, "\(k) \(same[k]!)")
    }
    // the whole image, and past it: clamped to it
    let whole = try #require(s.cropParams(box: frame.bounds.insetBy(dx: -50, dy: -50), ratio: (0, 0)))
    #expect(whole == ["cx": 0, "cy": 0, "cw": 1, "ch": 1])
    // held to 3:2, as darktable aligns it: the width over the height in
    // crop's input is 3:2 to a pixel
    let b = frame.bounds
    let box = CGRect(x: b.minX + 0.1 * b.width, y: b.minY + 0.1 * b.height, width: 0.5 * b.width, height: 0.6 * b.height)
    let held = try #require(s.cropParams(box: box, ratio: (3, 2)))
    let input = try #require(s.moduleInputSize(op: "crop"))
    let w = (held["cw"]! - held["cx"]!) * Double(input.width), h = (held["ch"]! - held["cy"]!) * Double(input.height)
    #expect(abs(w / h - (input.width >= input.height ? 1.5 : 2.0 / 3)) < 2 / h, "\(w) x \(h)")
    // nothing was set
    #expect(s.get(op: "crop", field: "cx").map { abs($0 - 0.2) < 1e-6 } == true)
  }

  /// with crop off, the box is the whole image
  @Test func anUnusedCropBoxesTheWholeImage() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 900, height: 600)
    s.setCropEditing(true)
    let editing = try #require(s.render())
    let frame = try #require(editing.crop)
    #expect(near(frame.box, frame.bounds, within: 1e-3))
    #expect(near(frame.bounds, CGRect(x: 0, y: 0, width: editing.region.imageWidth,
                                      height: editing.region.imageHeight), within: 0.5))
  }

  /// entering and leaving only marks the session: they never wait for a
  /// pass that is running
  @Test func enteringNeverWaitsForAPass() async throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 900, height: 600)
    cropped(s)
    _ = s.render()
    var worst = 0.0
    for on in [true, false, true, false] {
      // a pass from scratch, on a worker
      s.reprocess()
      let pass = Task.detached { s.render() }
      try await Task.sleep(for: .milliseconds(5))
      let t = ContinuousClock.now
      s.setCropEditing(on)
      let took = ContinuousClock.now - t
      worst = max(worst, Double(took.components.attoseconds) / 1e15 + Double(took.components.seconds) * 1e3)
      _ = await pass.value
      let next = try #require(s.render())
      #expect((next.crop != nil) == on)
    }
    #expect(worst < 1, "setCropEditing took \(worst) ms")
  }
}
