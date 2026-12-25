import Foundation
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import DarktableKit

/// a Photos of the test's own
final class FakePhotos: PhotosGate {
  struct Shot { var item: PhotosItem, bytes: [Int: String] }
  let shots: [String: Shot]
  /// downloads that stop halfway: they fail, or wait to be canceled
  let failing: Set<String>, waiting: Set<String>
  let isWaiting = Mutex(false)
  let refuses: Bool
  let added = Mutex<[String]>([])
  init(_ shots: [Shot], failing: Set<String> = [], waiting: Set<String> = [], refuses: Bool = false) {
    self.shots = Dictionary(uniqueKeysWithValues: shots.map { ($0.item.id, $0) })
    (self.failing, self.waiting, self.refuses) = (failing, waiting, refuses)
  }

  var chosen: [String]? { nil }
  func mayRead() async -> Bool { !refuses }
  func mayAdd() async -> Bool { !refuses }
  func item(_ id: String) -> PhotosItem? { shots[id]?.item }
  func write(_ file: PhotosItem.File, of item: PhotosItem, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
    let text = shots[item.id]!.bytes[file.index]!
    try Data(text.prefix(text.count / 2).utf8).write(to: url)
    progress(0.5)
    if failing.contains(item.id) { throw PhotosProblem(reason: "It is only in iCloud.") }
    if waiting.contains(item.id) {
      isWaiting.withLock { $0 = true }
      try await Task.sleep(for: .seconds(600))
    }
    try Data(text.utf8).write(to: url)
  }
  func add(_ file: URL) throws {
    if refuses { throw PhotosProblem(reason: "Photos didn’t allow it.") }
    added.withLock { $0.append(file.lastPathComponent) }
  }
}

private func shot(_ id: String, _ files: [(PhotosItem.File.Role, String)], _ text: String? = nil, date: Date? = nil) -> FakePhotos.Shot {
  let all = files.enumerated().map { i, file in
    PhotosItem.File(index: i, role: file.0, name: file.1, isRaw: UTType(filenameExtension: (file.1 as NSString).pathExtension)?.conforms(to: .rawImage) == true)
  }
  let bytes = Dictionary(uniqueKeysWithValues: all.map { ($0.index, "\(text ?? id) \($0.name) and more") })
  return .init(item: PhotosItem(id: id, files: all, date: date), bytes: bytes)
}

@MainActor struct PhotosImportTests {
  let root = emptyFolder("photos-import")
  var mac: URL { root.appending(path: "mac") }
  final class Library: Sendable {
    let paths = Mutex<[String]>([])
    func add(_ path: String) -> AddOutcome {
      paths.withLock { paths in
        if let i = paths.firstIndex(of: path) { return .known(photo: i + 1, folder: 1) }
        paths.append(path)
        return .added(photo: paths.count, folder: 1)
      }
    }
  }
  let library = Library()

  init() throws { try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true) }

  func importing(_ photos: FakePhotos) -> PhotosImporting {
    PhotosImporting(from: photos, in: root, add: { [library] in library.add($0) }, time: { _ in "2026:12:24 10:00:00" })
  }
  func run(_ photos: FakePhotos, _ ids: [String]) async throws -> PhotosReport {
    let importing = importing(photos)
    var told: PhotosReport?
    importing.onFinished = { told = $0 }
    #expect(importing.start(ids, by: CardSettings(folder: mac.path)))
    await importing.finished()
    return try #require(told)
  }
  /// every file under the folder, and nothing left where photos wait
  func there() -> [String] {
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "photos-import").path))
    let all = FileManager.default.enumerator(at: mac, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }
    return all.filter { !$0.hasDirectoryPath }.map { String($0.path.dropFirst(mac.path.count + 1)) }.sorted()
  }

  @Test func theOriginalIsChosen() {
    func chosen(_ files: [(PhotosItem.File.Role, String)]) -> String? { shot("a", files).item.original?.name }
    #expect(chosen([(.original, "1.HEIC"), (.alternate, "1.DNG")]) == "1.DNG")
    #expect(chosen([(.original, "1.DNG"), (.alternate, "1.JPG")]) == "1.DNG")
    #expect(chosen([(.original, "1.HEIC")]) == "1.HEIC")
    // edited, and a Live Photo's video
    #expect(chosen([(.other, "FullSizeRender.jpg"), (.other, "1.MOV"), (.original, "1.HEIC")]) == "1.HEIC")
    #expect(chosen([(.other, "1.MOV")]) == nil)
  }

  @Test func originalsBecomePhotos() async throws {
    let photos = FakePhotos([shot("a", [(.original, "1.HEIC"), (.alternate, "1.DNG"), (.other, "FullSizeRender.heic")]),
                             shot("b", [(.original, "2.HEIC"), (.other, "2.MOV")])])
    let report = try await run(photos, ["a", "b"])
    #expect(there() == ["2026/2026-12-24/1.DNG", "2026/2026-12-24/2.HEIC"])
    #expect(try String(contentsOf: mac.appending(path: "2026/2026-12-24/1.DNG"), encoding: .utf8) == "a 1.DNG and more")
    #expect(report.library.added == [1, 2] && report.problems.isEmpty && report.summary == "2 photos imported from Photos.")
  }

  @Test func aSecondImportCopiesNothing() async throws {
    let photos = FakePhotos([shot("a", [(.original, "1.DNG")])])
    _ = try await run(photos, ["a"])
    let again = try await run(photos, ["a"])
    #expect(there().count == 1 && again.copied == 0 && again.skipped == 1 && again.library.known == [1])
    #expect(again.summary == "1 was already there.")
  }

  @Test func anotherPhotoOfThatNameGetsANumber() async throws {
    let photos = FakePhotos([shot("a", [(.original, "1.DNG")]), shot("b", [(.original, "1.DNG")])])
    let report = try await run(photos, ["a", "b"])
    #expect(there() == ["2026/2026-12-24/1-2.DNG", "2026/2026-12-24/1.DNG"] && report.copied == 2)
  }

  @Test func aFailedDownloadLeavesNothingAndStopsNoOther() async throws {
    let photos = FakePhotos([shot("a", [(.original, "1.DNG")]), shot("b", [(.original, "2.DNG")])], failing: ["a"])
    let report = try await run(photos, ["a", "gone", "b"])
    #expect(there() == ["2026/2026-12-24/2.DNG"])
    #expect(report.failures.map(\.name) == ["1.DNG", "Photo 2"] && report.copied == 1)
    #expect(report.failures.first?.reason == "It is only in iCloud.")
  }

  @Test func stoppedInADownload() async throws {
    let photos = FakePhotos([shot("a", [(.original, "1.DNG")]), shot("b", [(.original, "2.DNG")]), shot("c", [(.original, "3.DNG")])], waiting: ["b"])
    let importing = importing(photos)
    importing.start(["a", "b", "c"], by: CardSettings(folder: mac.path))
    #expect(!importing.start(["a"], by: CardSettings(folder: mac.path)))
    await until { photos.isWaiting.withLock { $0 } }
    importing.cancel()
    await importing.finished()
    guard case .finished(let report) = importing.phase else { Issue.record("not finished"); return }
    #expect(report.isStopped && report.left == 2 && report.copied == 1 && report.failures.isEmpty)
    #expect(there() == ["2026/2026-12-24/1.DNG"])
  }

  @Test func many() async throws {
    let all = (0..<60).map { shot("\($0)", [(.original, "\($0).HEIC")]) }
    let report = try await run(FakePhotos(all), all.map(\.item.id))
    #expect(report.copied == 60 && there().count == 60)
  }

  @Test func namesPhotosDoesNotKnow() {
    #expect(SystemPhotos.name("IMG_1.DNG", .rawImage) == "IMG_1.DNG")
    #expect(SystemPhotos.name(nil, .heic) == "Photo.heic")
    #expect(SystemPhotos.name("a/b", .jpeg) == "a-b.jpeg")
  }
}

/// what Photos knows of a photo and its file does not
@Suite(.serialized) @MainActor struct PhotosPlaceTests {
  init() { _ = Fixture.engine }

  @Test func thePlaceGoesIntoTheLibrary() async throws {
    let root = emptyFolder("photos-place"), mac = root.appending(path: "mac")
    try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
    let source = root.appending(path: "test-photos/library/a")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try FileManager.default.copyItem(atPath: Fixture.raw, toPath: source.appending(path: "1.cr2").path)
    struct Placed: PhotosGate {
      let photos: FolderPhotos
      var chosen: [String]? { photos.chosen }
      func mayRead() async -> Bool { true }
      func mayAdd() async -> Bool { true }
      func item(_ id: String) -> PhotosItem? {
        var item = photos.item(id)
        item?.place = .init(latitude: -33.5, longitude: 151.25)
        item?.date = Date(timeIntervalSince1970: 0)
        return item
      }
      func write(_ file: PhotosItem.File, of item: PhotosItem, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await photos.write(file, of: item, to: url, progress: progress)
      }
      func add(_ file: URL) throws {}
    }
    let importing = PhotosImporting(from: Placed(photos: FolderPhotos(root: root.appending(path: "test-photos"))), in: root)
    for turn in 1...2 {
      importing.start(["a"], by: CardSettings(folder: mac.path))
      await importing.finished()
      guard case .finished(let report) = importing.phase else { Issue.record("not finished"); return }
      #expect(report.problems.isEmpty && report.copied == (turn == 1 ? 1 : 0) && report.skipped == (turn == 1 ? 0 : 1))
      let photo = try #require((report.library.added + report.library.known).first)
      let session = try #require(Fixture.engine.open(photo: photo)), path = try #require(PhotoLibrary.path(of: photo))
      let read = session.photoInfo(path: path).read
      #expect(abs((read.latitude ?? 0) + 33.5) < 1e-4 && abs((read.longitude ?? 0) - 151.25) < 1e-4)
      // the file's own date is kept
      #expect(!path.contains("/1970/"))
      // an edit in between changes the .xmp
      #expect(PhotoMarks(stars: turn, flag: .none, labels: []).write(image: photo))
    }
  }

  @Test func theDateOfAFileWithoutOne() throws {
    let xmp = try #require(PhotosImporting.sidecar(place: nil, date: Date(timeIntervalSince1970: 0), in: .gmt))
    #expect(xmp.contains("exif:DateTimeOriginal=\"1970:01:01 00:00:00\"") && !xmp.contains("GPS"))
    #expect(PhotosImporting.sidecar(place: nil, date: nil) == nil)
  }
}

struct PhotosExportTests {
  final class Work: ExportWork {
    let folder: URL, count: Int
    init(_ folder: URL, _ count: Int) { (self.folder, self.count) = (folder, count) }
    var done: Int { 0 }
    func cancel() {}
    var at: Int? { nil }
    func run(each: (Int, ExportResult.Image) -> Void) -> ExportResult {
      ExportResult(canceled: false, images: (0..<count).map {
        let image = ExportResult.Image(source: "/\($0).cr2", status: .exported,
                                       files: [makeFile(folder.appending(path: "\($0).jpg")).path], error: nil)
        each($0, image)
        return image
      })
    }
  }

  @Test(arguments: [false, true]) func eachFileIsOneNewPhoto(refuses: Bool) throws {
    let photos = FakePhotos([], refuses: refuses), folder = try PhotosExport.newFolder()
    do {
      let result = PhotosExport(Work(folder, 2), to: photos, by: folder).run()
      #expect(result.images.map(\.status) == (refuses ? [.failed, .failed] : [.exported, .exported]))
      #expect(result.files.isEmpty && photos.added.withLock { $0 } == (refuses ? [] : ["0.jpg", "1.jpg"]))
      if refuses { #expect(result.failures.first?.error == "Photos didn’t allow it.") }
    }
    #expect(!FileManager.default.fileExists(atPath: folder.path))
  }

  @Test func canceledItAddsNone() throws {
    let photos = FakePhotos([]), folder = try PhotosExport.newFolder()
    let export = PhotosExport(Work(folder, 2), to: photos, by: folder)
    export.cancel()
    #expect(export.run().canceled && photos.added.withLock { $0.isEmpty })
  }
}

/// nothing in the app can change or remove what is in Photos
struct PhotosGateTests {
  @Test func noCallThatChangesPhotos() throws {
    let sources = Fixture.repo.appending(path: "apple/Sources")
    let forbidden = ["PHAssetChangeRequest", "deleteAssets", "PHContentEditing", "PHAssetCollection", "PHCollection", "PHAdjustmentData",
                     "requestContentEditingInput", "PHPhotoLibraryChangeObserver", "creationRequestForAsset", "photoslibrary", "Photos Library"]
    let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }
      .filter { ["swift", "h", "m", "c"].contains($0.pathExtension) }
    #expect(files.count > 100)
    var changes = 0, importers: Set<String> = []
    for file in files {
      let text = try String(contentsOf: file, encoding: .utf8)
      for name in forbidden { #expect(!text.contains(name), "\(name) in \(file.lastPathComponent)") }
      changes += text.components(separatedBy: "performChanges").count - 1
      if text.contains("import Photos") || text.contains("PHPhotoLibrary") { importers.insert(file.lastPathComponent) }
    }
    // the one that adds a new photo
    #expect(changes == 1)
    #expect(importers.isSubset(of: ["PhotosGate.swift", "PhotosSheet.swift"]))
  }

  @Test func aTestRunNeverGetsTheUsersPhotos() {
    #expect(Photos.of(["DARKROOM_AUTOMATION": "/s"], home: "/h") is FolderPhotos)
    #expect(Photos.of(["DARKROOM_BENCH": "/b"], home: "/h") is FolderPhotos)
    #expect(Photos.of([:], home: "/h") is SystemPhotos)
  }
}
