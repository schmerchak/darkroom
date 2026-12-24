import CDTEngine
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import DarktableKit

/// the settings, apart from the engine
struct ExportSettingsTests {
  @Test func rememberedPerUser() throws {
    let defaults = Fixture.defaults()
    #expect(ExportSettings.load(from: defaults) == ExportSettings())
    var s = ExportSettings()
    s.format = "tiff"
    s.bitDepth = 16
    s.sizeMode = .longEdge
    s.longEdge = 1600
    s.profileType = ExportSettings.imageProfile
    s.includeLocation = false
    s.folder = "/tmp/out"
    s.template = "$(FILE_NAME)-web"
    s.conflict = .skip
    s.toPhotos = true
    s.save(to: defaults)
    #expect(ExportSettings.load(from: defaults) == s)
  }

  @Test func aResultThatCannotBeReadIsNoCleanFinish() {
    for data in [nil, Data(#"{"canceled":false,"images":[{"status":"new"}]}"#.utf8)] {
      let result = ExportResult(json: data, of: ["1", "2"])
      #expect(result.failures.map(\.source) == ["1", "2"] && result.files.isEmpty)
    }
  }

  // a value saved by an older build, or a preset, lacks later settings:
  // they take their defaults and the rest is kept
  @Test func olderValuesKeepWhatTheyHave() throws {
    let old = #"{"format":"png","quality":80,"folder":"/x","sizeMode":"someday"}"#
    let s = try JSONDecoder().decode(ExportSettings.self, from: Data(old.utf8))
    #expect(s.format == "png" && s.quality == 80 && s.folder == "/x")
    #expect(s.sizeMode == .original)
    #expect(s.template == ExportSettings().template && s.conflict == .uniqueName)
  }

  @Test func engineSettings() throws {
    var s = ExportSettings()
    s.sizeMode = .percent
    s.percent = 25
    s.allowEnlarging = true
    var o = try #require(JSONValue.parse(s.engineJSON)?.object)
    #expect(o["scale"] == 0.25 && o["max_size"] == nil)
    // enlarging is a long edge's option only
    #expect(o["upscale"] == false)
    #expect(o["on_conflict"] == "unique")
    s.sizeMode = .longEdge
    s.longEdge = 800
    s.conflict = .overwrite
    o = try #require(JSONValue.parse(s.engineJSON)?.object)
    #expect(o["max_size"] == 800 && o["scale"] == nil && o["upscale"] == true)
    #expect(o["on_conflict"] == "overwrite")
  }
}

@Suite(.serialized) @MainActor
struct ExportTests {
  func folder() throws -> URL {
    let url = Fixture.scratch.appending(path: "export-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  func settings(_ folder: URL) -> ExportSettings {
    var s = ExportSettings()
    s.folder = folder.path
    s.sizeMode = .longEdge
    s.longEdge = 600
    return s
  }

  func stem(_ path: String) -> String { URL(filePath: path).deletingPathExtension().lastPathComponent }

  @Test func formatsThisBuildHas() throws {
    let formats = Fixture.engine.exportFormats()
    let jpeg = try #require(formats.first { $0.name == "jpeg" })
    #expect(jpeg.extension == "jpg" && jpeg.quality?.max == 100 && jpeg.depths.map(\.bits) == [8])
    let tiff = try #require(formats.first { $0.name == "tiff" })
    #expect(tiff.quality == nil && tiff.depths.map(\.bits) == [8, 16, 32])
    #expect(tiff.depths.last?.float == true)
    #expect(tiff.depth(for: 16) == 16 && tiff.depth(for: 10) == 8)
  }

  @Test func templateNamesTheFile() throws {
    let raw = Fixture.raw
    let out = try folder()
    var s = settings(out)
    s.template = "$(FILE_NAME)-web"
    let names = try #require(Fixture.engine.exportNames(s, paths: [raw]))
    #expect(names == [[out.appending(path: stem(raw) + "-web.jpg").path]])
    // a subfolder in the template
    s.template = "small/$(FILE_NAME)"
    #expect(Fixture.engine.exportNames(s, paths: [raw]) == [[out.appending(path: "small/\(stem(raw)).jpg").path]])
  }

  @Test func conflictPolicies() throws {
    let raw = Fixture.raw
    let out = try folder()
    var s = settings(out)
    let taken = out.appending(path: stem(raw) + ".jpg").path
    FileManager.default.createFile(atPath: taken, contents: Data())
    #expect(Fixture.engine.exportNames(s, paths: [raw]) == [[out.appending(path: stem(raw) + "_01.jpg").path]])
    s.conflict = .overwrite
    #expect(Fixture.engine.exportNames(s, paths: [raw]) == [[taken]])
    s.conflict = .skip
    #expect(Fixture.engine.exportNames(s, paths: [raw]) == [[]])
    let job = try #require(Fixture.engine.export(s, paths: [raw]))
    let result = job.run()
    #expect(result.images.map(\.status) == [.skipped] && result.files.isEmpty)
    #expect(try FileManager.default.attributesOfItem(atPath: taken)[.size] as? Int == 0)
  }

  // the saved edit, at the size and in the profile asked for
  @Test func exportsTheSavedEdit() throws {
    let raw = Fixture.raw
    let out = try folder()
    let session = try #require(Fixture.engine.open(path: raw))
    #expect(session.set(op: "exposure", field: "exposure", value: 2))
    #expect(session.save())

    let job = try #require(Fixture.engine.export(settings(out), paths: [raw]))
    #expect(job.count == 1 && job.done == 0)
    let result = job.run()
    #expect(job.done == 1)
    let image = try #require(result.images.first)
    #expect(image.status == .exported && image.error == nil)
    let file = try #require(image.files.first)
    #expect(file == out.appending(path: stem(raw) + ".jpg").path)

    let source = try #require(CGImageSourceCreateWithURL(URL(filePath: file) as CFURL, nil))
    let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    let w = try #require(props[kCGImagePropertyPixelWidth] as? Int)
    let h = try #require(props[kCGImagePropertyPixelHeight] as? Int)
    #expect(max(w, h) == 600)
    #expect((props[kCGImagePropertyProfileName] as? String)?.contains("sRGB") == true)
    #expect(props[kCGImagePropertyExifDictionary] != nil)
    let bright = try meanGray(file)

    // the edit undone and saved: the export follows
    #expect(session.set(op: "exposure", field: "exposure", value: 0))
    #expect(session.save())
    let again = try #require(Fixture.engine.export(settings(out), paths: [raw])).run()
    let second = try #require(again.files.first)
    #expect(second == out.appending(path: stem(raw) + "_01.jpg").path)
    #expect(try meanGray(second) < bright - 0.1)
  }

  @Test func metadataLeftOut() throws {
    let raw = Fixture.raw
    var s = settings(try folder())
    s.includeMetadata = false
    s.includeLocation = false
    let file = try #require(Fixture.engine.export(s, paths: [raw])?.run().files.first)
    let source = try #require(CGImageSourceCreateWithURL(URL(filePath: file) as CFURL, nil))
    let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
    #expect(exif?[kCGImagePropertyExifExposureTime] == nil)
    // the profile is not metadata
    #expect((props[kCGImagePropertyProfileName] as? String)?.contains("sRGB") == true)
  }

  func data(_ path: String) -> Data? { FileManager.default.contents(atPath: path) }

  /// a photo that is a JPEG, alone in a folder
  func jpeg() throws -> String {
    let made = try #require(Fixture.engine.export(settings(try folder()), paths: [Fixture.raw])?.run().files.first)
    let path = try folder().appending(path: "a.jpg").path
    try FileManager.default.moveItem(atPath: made, toPath: path)
    return path
  }

  // "Replace" replaces an earlier export, never the photo it is made from
  @Test func theOriginalIsNeverReplaced() throws {
    let path = try jpeg(), before = try #require(data(path))
    let folder = URL(filePath: path).deletingLastPathComponent()
    var s = settings(folder)
    s.longEdge = 200
    s.conflict = .overwrite
    let beside = folder.appending(path: "a_01.jpg").path
    // twice: the second replaces the first
    for _ in 0..<2 {
      #expect(Fixture.engine.exportNames(s, paths: [path]) == [[beside]])
      let result = try #require(Fixture.engine.export(s, paths: [path])).run()
      #expect(result.files == [beside])
      #expect(data(path) == before)
      #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["a.jpg", "a_01.jpg"])
    }
    // by another name of the same file
    let link = try self.folder()
    try FileManager.default.linkItem(atPath: path, toPath: link.appending(path: "a.jpg").path)
    s.folder = link.path
    #expect(Fixture.engine.exportNames(s, paths: [path]) == [[link.appending(path: "a_01.jpg").path]])
  }

  // canceled while it writes: what was there stays, and nothing else does
  @Test func aCanceledExportLeavesTheEarlierFile() throws {
    let raw = Fixture.raw, out = try folder()
    let earlier = out.appending(path: stem(raw) + ".jpg").path
    let part = out.appending(path: ".\(stem(raw)).jpg.part").path
    var s = settings(out)
    s.sizeMode = .original
    s.conflict = .overwrite
    // a busy machine may see the file too late, and the export is done: again
    for _ in 0..<20 {
      try Data("earlier".utf8).write(to: URL(filePath: earlier))
      let job = try #require(Fixture.engine.export(s, paths: [raw]))
      let done = Mutex<ExportResult?>(nil)
      let work = EngineLockTests.Work { let r = job.run(); done.withLock { $0 = r } }
      work.start()
      let limit = ContinuousClock.now + .seconds(60)
      while !FileManager.default.fileExists(atPath: part), done.withLock({ $0 }) == nil, ContinuousClock.now < limit { usleep(100) }
      job.cancel()
      #expect(work.ended())
      let result = try #require(done.withLock { $0 })
      if result.images.map(\.status) == [.exported] { continue }
      #expect(result.images.map(\.status) == [.canceled] && result.files.isEmpty)
      #expect(data(earlier) == Data("earlier".utf8))
      #expect(try FileManager.default.contentsOfDirectory(atPath: out.path) == [stem(raw) + ".jpg"])
      return
    }
    Issue.record("never canceled in time")
  }

  // each writes to a file of another name first: no format minds
  @Test func everyFormatWritesItsFile() throws {
    let raw = Fixture.raw
    for format in Fixture.engine.exportFormats() {
      let out = try folder()
      var s = settings(out)
      s.format = format.name
      s.longEdge = 200
      s.conflict = .overwrite
      let result = try #require(Fixture.engine.export(s, paths: [raw])).run()
      let name = "\(stem(raw)).\(format.extension)"
      #expect(result.files == [out.appending(path: name).path] && result.failures.isEmpty, "\(format.name)")
      #expect(try FileManager.default.contentsOfDirectory(atPath: out.path) == [name], "\(format.name)")
      #expect((data(out.appending(path: name).path)?.count ?? 0) > 1000, "\(format.name)")
      // darktable's TIFFs tell where they are
      guard format.name == "tiff" else { continue }
      let source = try #require(CGImageSourceCreateWithURL(out.appending(path: name) as CFURL, nil))
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
      let document = (props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFDocumentName]
      #expect(document as? String == out.appending(path: name).path)
    }
  }

  // one the library does not have: it is added, and nothing is written there
  @Test func aNewPhotoGetsNoSidecar() throws {
    let raw = Fixture.raw, out = try folder()
    #expect(Fixture.engine.exportNames(settings(out), paths: [raw])?.first?.count == 1)
    #expect(!FileManager.default.fileExists(atPath: raw + ".xmp"))
    #expect(try #require(Fixture.engine.export(settings(out), paths: [raw])).run().files.count == 1)
    #expect(!FileManager.default.fileExists(atPath: raw + ".xmp"))
  }

  // another write that failed meanwhile took the photo's edit with it, as
  // both were on one connection
  @Test func theLibraryIsLockedWhileItsEditIsRead() throws {
    let raw = Fixture.raw
    do {
      let s = try #require(Fixture.engine.open(path: raw))
      s.set(op: "exposure", field: "exposure", value: 2)
    }
    dte_test_unlocked_writes(1)
    let result = try #require(Fixture.engine.export(settings(try folder()), paths: [raw])).run()
    #expect(dte_test_unlocked_writes(0) == 0)
    #expect(result.files.count == 1)
    #expect(try #require(Fixture.engine.open(path: raw)).get(op: "exposure", field: "exposure") == 2)
  }

  // as /tmp is /private/tmp
  @Test func aPhotoByAnotherWayHasItsEdit() async throws {
    let real = try folder(), way = Fixture.scratch.appending(path: "way-\(UUID().uuidString)")
    let path = real.appending(path: "a.cr2").path
    try FileManager.default.copyItem(atPath: Fixture.raw, toPath: path)
    try FileManager.default.createSymbolicLink(at: way, withDestinationURL: real)
    let s = try #require(Fixture.engine.open(path: path))
    s.set(op: "exposure", field: "exposure", value: 2)
    #expect(s.save())
    // in the library only
    try FileManager.default.removeItem(atPath: path + ".xmp")
    let out = try folder()
    let direct = try #require(Fixture.engine.export(settings(out), paths: [path])?.run().files.first)
    let linked = try #require(Fixture.engine.export(settings(out), paths: [way.path + "/a.cr2"])?.run().files.first)
    #expect(try abs(meanGray(direct) - meanGray(linked)) < 0.001)
    #expect(await PhotoLibrary.photos(in: .folder(try #require(PhotoLibrary.photos(in: .all)
      .first { $0.id == s.libraryID }).folder)).count == 1)
  }

  @Test func canceledBeforeItStarts() throws {
    let out = try folder()
    let job = try #require(Fixture.engine.export(settings(out), paths: [Fixture.raw, Fixture.raw]))
    job.cancel()
    let result = job.run()
    #expect(result.canceled && result.images.map(\.status) == [.canceled, .canceled])
    #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
  }

  @Test func failureHasAReason() throws {
    var s = settings(URL(filePath: "/System/no-such-folder"))
    s.template = "$(FILE_NAME)"
    let result = try #require(Fixture.engine.export(s, paths: [Fixture.raw])).run()
    #expect(result.images.first?.status == .failed)
    #expect(result.images.first?.error?.contains("could not be created") == true)
  }

  @Test func refusesBadSettings() {
    var s = ExportSettings()
    s.format = "nonesuch"
    #expect(Fixture.engine.export(s, paths: [Fixture.raw]) == nil)
    #expect(Fixture.engine.exportNames(s, paths: [Fixture.raw]) == nil)
  }

  /// the file's mean gray, 0 to 1
  func meanGray(_ path: String) throws -> Double {
    let source = try #require(CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let w = image.width, h = image.height
    var px = [UInt8](repeating: 0, count: w * h)
    let ctx = try #require(CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return Double(px.reduce(0) { $0 + Int($1) }) / Double(w * h) / 255
  }
}
