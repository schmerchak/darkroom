import CryptoKit
import Foundation
import Testing
@testable import DarktableKit

/// a photo as it opened, without the user's edit, crop kept
@Suite(.serialized) @MainActor
struct BeforeTests {
  func open(_ path: String) throws -> EditSession {
    let s = try #require(Fixture.engine.open(path: path))
    s.setViewport(width: 400, height: 400)
    return s
  }
  func before(_ s: EditSession) throws -> EditSession {
    let b = try #require(s.before())
    b.setViewport(width: 400, height: 400)
    return b
  }
  func edit(_ s: EditSession) {
    #expect(s.set(op: "exposure", field: "exposure", value: 2))
    #expect(s.setEnabled(op: "sigmoid", false))
    #expect(s.set(op: "colorbalancergb", field: "saturation_global", value: 0.5))
  }
  func crop(_ s: EditSession) {
    #expect(s.set(op: "crop", field: "cx", value: 0.25) && s.set(op: "crop", field: "ch", value: 0.75))
    #expect(s.set(op: "ashift", field: "rotation", value: 3))
  }

  /// the largest difference of any channel of any pixel
  func difference(_ a: Frame, _ b: Frame) -> Float {
    guard a.width == b.width, a.height == b.height else { return .infinity }
    return zip(a.pixels, b.pixels).reduce(0) { max($0, abs($1.0 - $1.1)) }
  }

  @Test func itIsThePhotoAsItOpened() throws {
    let s = try open(Fixture.raw)
    let opened = try #require(s.render())
    edit(s)
    let edited = try #require(s.render()), shown = try #require(try before(s).render())
    #expect(difference(edited, opened) > 0.1)
    #expect(difference(shown, opened) < 1e-3)
  }

  // the edit was there when the photo was opened, from its sidecar
  @Test func anEditFromLastTimeIsNotInIt() throws {
    let path = Fixture.raw
    let opened: Frame
    do {
      let s = try open(path)
      opened = try #require(s.render())
      edit(s)
      crop(s)
    }
    let s = try open(path)
    #expect(s.get(op: "exposure", field: "exposure") == 2)
    let b = try before(s)
    let shown = try #require(b.render()), edited = try #require(s.render())
    #expect(shown.region == edited.region && shown.orientation == edited.orientation)
    // the crop taken off again, the whole photo is as it opened
    #expect(s.setEnabled(op: "crop", false) && s.setEnabled(op: "ashift", false))
    #expect(b.followGeometry(of: s))
    #expect(difference(try #require(b.render()), opened) < 1e-3)
  }

  @Test func theCropAndTurnAreKept() throws {
    let s = try open(Fixture.raw)
    crop(s)
    let cropped = try #require(s.render())
    edit(s)
    let b = try before(s)
    #expect(difference(try #require(b.render()), cropped) < 1e-3)
    #expect(!b.followGeometry(of: s))
    // turned since: it follows, and back
    #expect(s.set(op: "ashift", field: "rotation", value: -5))
    #expect(b.followGeometry(of: s))
    let turned = try #require(b.render())
    #expect(turned.region.imageSize == (try #require(s.render())).region.imageSize)
    #expect(difference(turned, cropped) > 0.01)
    #expect(s.set(op: "ashift", field: "rotation", value: 3) && b.followGeometry(of: s))
    #expect(difference(try #require(b.render()), cropped) < 1e-3)
  }

  // zoomed in, it shows the same part of the photo
  @Test func itZoomsAsTheEditDoes() throws {
    let s = try open(Fixture.raw)
    crop(s)
    let b = try before(s)
    for x in [s, b] { x.setZoom(.region(scale: 1, x: 0.4, y: 0.6)) }
    // the first pass finds the photo's size
    for x in [s, b] { _ = x.render(); x.setZoom(.region(scale: 0.99, x: 0.4, y: 0.6)) }
    let after = try #require(s.render()), shown = try #require(b.render())
    #expect(!shown.region.isWhole && shown.region == after.region)
  }

  @Test func nothingOfItIsSaved() throws {
    let path = Fixture.raw
    let s = try open(path)
    edit(s)
    #expect(s.save())
    let sidecar = try Data(contentsOf: URL(filePath: path + ".xmp"))
    do {
      let b = try before(s)
      _ = b.render()
      // what a stray edit would do
      #expect(b.set(op: "exposure", field: "exposure", value: -3) && b.save() && !b.write(.tag("stray", attached: true)))
      _ = b.render()
      // the edit saves beside it
      #expect(s.set(op: "exposure", field: "exposure", value: 1.25) && s.save())
      #expect(try Data(contentsOf: URL(filePath: path + ".xmp")) != sidecar)
    }
    let after = try Data(contentsOf: URL(filePath: path + ".xmp"))
    #expect(s.save())
    #expect(try Data(contentsOf: URL(filePath: path + ".xmp")) == after)
    let again = try open(path)
    #expect(again.get(op: "exposure", field: "exposure") == 1.25 && !again.photoInfo(path: path).tags.contains("stray"))
  }

  @Test func aPhotoOnlyLookedAtGetsNoSidecar() throws {
    let path = Fixture.raw
    let s = try open(path)
    _ = try #require(try before(s).render())
    #expect(s.save() && !FileManager.default.fileExists(atPath: path + ".xmp"))
  }

  // film replaces the view transform: neither is in it
  @Test func filmIsNotInIt() throws {
    let s = try open(Fixture.raw)
    let opened = try #require(s.render())
    #expect(s.setEnabled(op: "spektrafilm", true) && s.setEnabled(op: "sigmoid", false))
    _ = s.render()
    #expect(difference(try #require(try before(s).render()), opened) < 1e-3)
  }
}
