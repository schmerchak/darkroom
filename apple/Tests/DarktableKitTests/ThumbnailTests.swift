import CDTEngine
import CoreGraphics
import Foundation
import IOSurface
import ImageIO
import Synchronization
import Testing
@testable import DarktableKit

/// thumbnails of real photos, beside the canvas and the user's marks
@Suite(.serialized) @MainActor
struct ThumbnailTests {
  let directory = Fixture.scratch.appending(path: "thumbnails-\(UUID())")
  var maker: LibraryThumbnails { LibraryThumbnails(store: ThumbnailStore(directory: directory, limit: 1 << 30)) }

  func open(_ path: String = Fixture.raw, side: Int = 512) throws -> EditSession {
    let s = try #require(Fixture.engine.open(path: path))
    s.setViewport(width: side, height: side)
    return s
  }

  final class Finished: Sendable { let flag = Atomic(false) }

  func off<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T { await Task.detached { work() }.value }

  /// sRGB values, 0 to 1, three a pixel, as a screen would show them
  func values(_ image: CGImage) -> [Float] {
    var px = [Float](repeating: 0, count: image.width * image.height * 4)
    let info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    px.withUnsafeMutableBytes { b in
      let c = CGContext(data: b.baseAddress, width: image.width, height: image.height, bitsPerComponent: 32,
                        bytesPerRow: image.width * 16, space: CGColorSpace(name: CGColorSpace.extendedSRGB)!, bitmapInfo: info)!
      c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return stride(from: 0, to: px.count, by: 4).flatMap { px[$0..<$0 + 3] }.map { min(max($0, 0), 1) }
  }
  func values(_ frame: Frame) -> [Float] {
    stride(from: 0, to: frame.pixels.count, by: 4).flatMap { frame.pixels[$0..<$0 + 3] }.map {
      let v = min(max($0, 0), 1)
      return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }
  }
  /// of each channel, over all pixels
  func means(_ v: [Float]) -> [Float] {
    (0..<3).map { c in stride(from: c, to: v.count, by: 3).reduce(Float(0)) { $0 + v[$1] } / Float(v.count / 3) }
  }
  func difference(_ a: [Float], _ b: [Float]) -> Float {
    a.count == b.count ? zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Float(a.count) : .infinity
  }

  /// the photo as its session has it, saved, against its thumbnail
  func compare(_ s: EditSession) async throws -> (canvas: [Float], thumbnail: [Float]) {
    let frame = try #require(s.render())
    #expect(s.save())
    let id = s.libraryID, maker = maker
    #expect(await off { maker.quick(photo: id, size: 512) } == nil)
    let made = await off { maker.render(photo: id, size: 512) }
    let image = try #require(made.image)
    #expect(made.state == .ready && abs(image.width - frame.width) <= 1 && abs(image.height - frame.height) <= 1)
    let canvas = values(frame), thumbnail = values(image)
    #expect(zip(means(canvas), means(thumbnail)).allSatisfy { abs($0 - $1) < 0.002 })
    // kept, and read back the same
    let kept = try #require(await off { maker.quick(photo: id, size: 512) }?.image)
    #expect(difference(values(kept), thumbnail) < 0.02)
    return (canvas, thumbnail)
  }

  @Test func aColorPhotoIsAsOnTheCanvas() async throws {
    // the Sony's sky is outside of sRGB then. a side can differ by a pixel
    for path in [Fixture.raw] + (SonyFixture.present ? [SonyFixture.raw] : []) {
      let s = try open(path)
      #expect(s.set(op: "exposure", field: "exposure", value: 1) && s.set(op: "colorbalancergb", field: "saturation_global", value: 0.8))
      let (canvas, thumbnail) = try await compare(s)
      #expect(canvas.count != thumbnail.count || difference(canvas, thumbnail) < 0.005)
    }
  }

  @Test func aCroppedAndTurnedPhotoIsAsOnTheCanvas() async throws {
    let s = try open()
    #expect(s.set(op: "exposure", field: "exposure", value: 1.5))
    #expect(s.set(op: "crop", field: "cx", value: 0.3) && s.set(op: "crop", field: "ch", value: 0.6))
    #expect(s.set(op: "ashift", field: "rotation", value: 7))
    #expect(s.set(op: "flip", field: "orientation", value: Double(Orientation.clockwise.rawValue)))
    let (canvas, thumbnail) = try await compare(s)
    #expect(difference(canvas, thumbnail) < 0.005)
  }

  // every way a file can be turned, on a JPEG that tells it
  @Test func aPhotoWithoutAnEditIsTurnedAsOnTheCanvas() async throws {
    let source = CGContext(data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for (i, color) in [(0.9, 0.1, 0.1), (0.1, 0.8, 0.1), (0.1, 0.1, 0.9), (0.9, 0.9, 0.2)].enumerated() {
      source.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
      source.fill(CGRect(x: i % 2 * 160, y: i / 2 * 100, width: 160, height: 100))
    }
    for exif in 1...8 {
      let url = Fixture.scratch.appending(path: "turned-\(exif)-\(UUID()).jpg")
      let to = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
      CGImageDestinationAddImage(to, source.makeImage()!, [kCGImagePropertyOrientation: exif, kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
      #expect(CGImageDestinationFinalize(to))
      let s = try open(url.path, side: 256), frame = try #require(s.render())
      let id = s.libraryID, maker = maker
      let image = try #require(await off { maker.quick(photo: id, size: 256) }?.image)
      #expect(abs(image.width - frame.width) <= 1 && abs(image.height - frame.height) <= 1, "orientation \(exif)")
      // each quarter's middle
      func colors(_ v: [Float], _ w: Int, _ h: Int) -> [Int] {
        [(1, 1), (3, 1), (1, 3), (3, 3)].map { x, y in
          let i = (h * y / 4 * w + w * x / 4) * 3
          return v[i] > 0.5 && v[i + 1] > 0.5 ? 3 : (0..<3).max { v[i + $0] < v[i + $1] }!
        }
      }
      #expect(colors(values(image), image.width, image.height) == colors(values(frame), frame.width, frame.height), "orientation \(exif)")
    }
  }

  // twenty photos in a folder, some edited, one gone, one cut off, one not a
  // photo any more: all are told of, nothing is written beside them, and none
  // is left decoded
  @Test func aFolderOfThem() async throws {
    var ids: [Int] = [], paths: [String] = []
    for i in 0..<20 {
      let path = i % 10 == 9 && SonyFixture.present ? SonyFixture.raw : Fixture.raw
      let s = try open(path)
      if i % 4 == 0 { #expect(s.set(op: "exposure", field: "exposure", value: Double(i) / 10) && s.save()) }
      ids.append(s.libraryID)
      paths.append(path)
    }
    // as when the app was launched since
    for id in ids { _ = dte_image_decoded(Int32(id), 1) }
    try FileManager.default.removeItem(atPath: paths[1])
    try Data(contentsOf: URL(filePath: paths[2])).prefix(1000).write(to: URL(filePath: paths[2]))
    try Data().write(to: URL(filePath: paths[3]))
    func beside() -> [String: Date] {
      Dictionary(uniqueKeysWithValues: paths.compactMap { p in
        (try? FileManager.default.attributesOfItem(atPath: p + ".xmp")[.modificationDate] as? Date).map { (p, $0) }
      })
    }
    let before = beside()
    #expect(before.count == 5)

    let q = ThumbnailQueue(directory: directory)
    var ready: [Int] = []
    q.onReady = { ready.append($0) }
    q.want("grid", visible: Array(ids[..<12]), near: Array(ids[12...]), pixels: 400)
    await until { q.isIdle && ready.count >= 20 }
    #expect(ready.sorted() == ids.sorted())
    let states = ids.map { q.thumbnail(of: $0, pixels: 400)?.state }
    #expect(states[1] == .missing && states[2] == .damaged && states[3] == .damaged)
    #expect(states.enumerated().allSatisfy { [1, 2, 3].contains($0.offset) || $0.element == .ready })
    #expect(ids.enumerated().allSatisfy { i, id in
      let image = q.thumbnail(of: id, pixels: 400)?.image
      return [1, 2, 3].contains(i) ? image == nil : image.map { max($0.width, $0.height) > 400 && max($0.width, $0.height) <= 512 } ?? false
    })
    #expect(beside() == before)
    // put right: tried again
    try FileManager.default.removeItem(atPath: paths[3])
    try FileManager.default.copyItem(atPath: paths[5], toPath: paths[3])
    q.retryFailed()
    await until { q.thumbnail(of: ids[3], pixels: 400)?.state == .ready }
    // the few decoded photos the cache holds are not pushed out by these
    #expect(ids.enumerated().allSatisfy { $0.offset % 4 != 0 || dte_image_decoded(Int32($0.element), 0) == 0 })
  }

  // edited, saved and told of: another, also for the next launch. the file
  // taken away, the last one is still shown
  @Test func madeAgainAfterAnEdit() async throws {
    let path = Fixture.raw, s = try open(path), id = s.libraryID, maker = maker
    let camera = try #require(await off { maker.quick(photo: id, size: 256) }?.image)
    #expect(s.set(op: "exposure", field: "exposure", value: 3) && s.save())
    #expect(await off { maker.quick(photo: id, size: 256) } == nil)
    let edited = try #require(await off { maker.render(photo: id, size: 256) }.image)
    #expect(means(values(edited))[1] - means(values(camera))[1] > 0.05)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("\(id)-") }.count == 1)
    // Reset All: the camera's again
    #expect(s.discardHistory())
    #expect(await off { maker.quick(photo: id, size: 256) }?.image?.width == camera.width)
    try FileManager.default.removeItem(atPath: path)
    let gone = try #require(await off { maker.quick(photo: id, size: 256) })
    #expect(gone.state == .missing && gone.image != nil)
    #expect(await off { maker.quick(photo: 1 << 27, size: 256) }?.state == .missing)
  }

  @Test func onADiskThatIsNotConnected() async {
    #expect(dte_library_exec("""
      INSERT INTO main.film_rolls (id, folder) VALUES (6000000, '/Volumes/no such disk/DCIM');
      INSERT INTO main.images (id, group_id, film_id, filename, version, flags) VALUES (6000000, 6000000, 6000000, 'a.ARW', 0, 0);
      """) == 0)
    let maker = maker
    #expect(await off { maker.quick(photo: 6_000_000, size: 256) }?.state == .offline)
  }

  // darktable writes a photo's stars back as they were when it began to
  // decode it (dte_hold_decoded())
  @Test func marksGivenWhileAThumbnailIsMadeStay() async throws {
    let source = SonyFixture.present ? SonyFixture.source.path : Fixture.raw
    for i in 0..<6 {
      let path = Fixture.scratch.appending(path: "marks-\(UUID()).\((source as NSString).pathExtension)").path
      try FileManager.default.copyItem(atPath: source, toPath: path)
      let id: Int
      do {
        let s = try open(path)
        id = s.libraryID
        #expect(s.set(op: "exposure", field: "exposure", value: 1) && s.save())
      }
      // not decoded any more
      #expect(dte_image_decoded(Int32(id), 1) == 0)
      let maker = maker
      let finished = Finished()
      async let made = off {
        defer { finished.flag.store(true, ordering: .releasing) }
        return maker.render(photo: id, size: 256)
      }
      // a busy machine may miss it: it is forgotten once the render is done
      while dte_image_decoded(Int32(id), 0) == 0, !finished.flag.load(ordering: .acquiring) { await Task.yield() }
      try await Task.sleep(for: .milliseconds(5 * i))
      let marks = PhotoMarks(stars: 4, flag: .reject, labels: [.green])
      #expect(await off { marks.write(image: id) })
      #expect(await made.image != nil)
      #expect(PhotoMarks.read(image: id) == marks)
    }
  }
}

struct ThumbnailSurfaceTests {
  /// what a layer shows is the picture: its pixels, turned no way, and its
  /// colors
  @Test(arguments: [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.adobeRGB1998].map { $0 as String })
  func surfaceIsTheImage(_ name: String) throws {
    let space = try #require(CGColorSpace(name: name as CFString))
    // a width that leaves room at the end of a surface's rows
    let c = try #require(CGContext(data: nil, width: 37, height: 5, bitsPerComponent: 8, bytesPerRow: 37 * 4, space: space,
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let rgba = try #require(c.data).assumingMemoryBound(to: UInt8.self)
    for y in 0..<5 { for x in 0..<37 { for i in 0..<4 { rgba[(y * 37 + x) * 4 + i] = UInt8([x * 6, y * 50, x + y, 255][i]) } } }
    let thumbnail = Thumbnail(image: c.makeImage())

    let surface = try #require(thumbnail.surface), image = try #require(thumbnail.image)
    let sizes: [Int] = [surface.width, surface.height, image.width, image.height]
    #expect(sizes == [37, 5, 37, 5])
    #expect(image.colorSpace.map { CFEqual($0, space) } == true)
    let list = try #require(IOSurfaceCopyValue(surface, kIOSurfaceColorSpace))
    let itsSpace: CGColorSpace? = CGColorSpace(propertyListPlist: list)
    #expect(itsSpace.map { CFEqual($0, space) } == true)
    let shown = surface.baseAddress.assumingMemoryBound(to: UInt8.self)
    let kept = try #require(image.dataProvider?.data as Data?)
    for y in 0..<5 { for x in 0..<37 {
      let at = y * surface.bytesPerRow + x * 4, want = (y * 37 + x) * 4
      let pixel: [UInt8] = [shown[at + 2], shown[at + 1], shown[at]], was: [UInt8] = [rgba[want], rgba[want + 1], rgba[want + 2]]
      #expect(pixel == was)
      #expect(kept[at] == shown[at])
    } }
  }
}
