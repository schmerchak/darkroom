import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import DarktableKit

/// the proportions the grid lays a photo out with, before anything of it is
/// decoded: they are those of the pictures that come
@Suite(.serialized) @MainActor
struct PhotoProportionsTests {
  let root: URL
  init() throws {
    _ = Fixture.engine
    root = Fixture.scratch.appending(path: "proportions-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  func add(_ path: String) throws -> Int {
    guard case .added(let photo, _) = PhotoLibrary.add(path) else { throw CocoaError(.fileReadUnknown) }
    return photo
  }
  func listed(_ photo: Int) async throws -> LibraryPhoto { try #require(await PhotoLibrary.photos(in: .all).first { $0.id == photo }) }
  func rendered(_ photo: Int) throws -> Double {
    let image = try #require(LibraryThumbnails(store: ThumbnailStore(directory: root.appending(path: "t"), limit: 1 << 20))
      .render(photo: photo, size: 1024).image)
    return Double(image.width) / Double(image.height)
  }

  // opening it decodes the raw, and the library then has the sensor's size
  @Test func anUneditedPhotoKeepsThemAsItIsOpened() async throws { try await keepsThemAsItIsOpened(Fixture.raw) }
  @Test(.enabled(if: SonyFixture.present, "examples/_FER2603.ARW is not there"))
  func anUneditedSonyPhotoKeepsThemAsItIsOpened() async throws { try await keepsThemAsItIsOpened(SonyFixture.raw) }

  func keepsThemAsItIsOpened(_ raw: String) async throws {
    let photo = try add(raw)
    let added = try await listed(photo)
    #expect(abs(added.aspect! - 1.5) < 0.001 && added.isMeasured)
    do { _ = try #require(Fixture.engine.open(photo: photo)) }
    #expect(try await listed(photo).aspect == added.aspect)
    #expect(try abs(rendered(photo) - 1.5) < 0.01)
  }

  @Test func aCropAndATurnAreMeasuredOnceSaved() async throws {
    let photo = try add(Fixture.raw)
    let s = try #require(Fixture.engine.open(photo: photo))
    #expect(s.set(op: "crop", field: "cx", value: 0.3) && s.set(op: "crop", field: "ch", value: 0.6) && s.save())
    let saved = try await listed(photo)
    #expect(!saved.isMeasured && abs(saved.aspect! - 1.5) < 0.001)
    let aspect = try #require(PhotoLibrary.measure(photo))
    #expect(abs(aspect - 1.5 * 0.7 / 0.6) < 0.01)
    #expect(try abs(rendered(photo) - aspect) < 0.005)
    #expect(try await listed(photo).aspect == aspect)
    #expect(try await listed(photo).isMeasured)
    // an edit that leaves the size alone leaves this too
    #expect(s.set(op: "exposure", field: "exposure", value: 1) && s.save())
    let kept = try await listed(photo)
    #expect(kept.aspect == aspect && kept.isMeasured)
    #expect(s.set(op: "flip", field: "orientation", value: Double(Orientation.clockwise.rawValue)) && s.save())
    #expect(try await listed(photo).isMeasured == false)
    let turned = try #require(PhotoLibrary.measure(photo))
    #expect(turned < 1)
    #expect(try abs(rendered(photo) - turned) < 0.005)
  }

  // edited in darktable, or by another library's Darkroom
  @Test func theyAreKnownAsAPhotoWithASidecarIsAdded() async throws {
    let first = Fixture.raw, path = root.appending(path: "1.cr2").path
    do {
      let s = try #require(Fixture.engine.open(path: first))
      #expect(s.set(op: "crop", field: "cw", value: 0.5) && s.save())
    }
    try FileManager.default.copyItem(atPath: first, toPath: path)
    try FileManager.default.copyItem(atPath: first + ".xmp", toPath: path + ".xmp")
    let photo = try await listed(try add(path))
    #expect(photo.isEdited && photo.isMeasured && abs(photo.aspect! - 0.75) < 0.01)
  }

  @Test func aFileThatSaysHowItIsTurned() async throws {
    let context = CGContext(data: nil, width: 300, height: 123, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for (orientation, want) in [(1, 300.0 / 123), (6, 123.0 / 300)] {
      let file = root.appending(path: "\(orientation).jpg")
      let to = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
      CGImageDestinationAddImage(to, context.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
      #expect(CGImageDestinationFinalize(to))
      let photo = try add(file.path), aspect = try #require(try await listed(photo).aspect)
      #expect(abs(aspect / want - 1) < 0.011, "\(orientation): \(aspect)")
      let picture = try #require(LibraryThumbnails(store: ThumbnailStore(directory: root.appending(path: "t"), limit: 1 << 20))
        .quick(photo: photo, size: 256)?.image)
      #expect(abs(Double(picture.width) / Double(picture.height) / aspect - 1) < 0.02)
    }
  }
}
