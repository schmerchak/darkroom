import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// why a folder of this Mac cannot be looked into
public enum FolderTrouble: Error, Equatable, Sendable {
  /// macOS asked the user, who did not allow it, now or before
  case refused
  /// the disk's own permissions
  case noPermission
  case missing, offline, unreadable

  init(_ error: any Error, path: String) {
    var error: NSError? = error as NSError
    while let e = error, e.domain != NSPOSIXErrorDomain { error = e.userInfo[NSUnderlyingErrorKey] as? NSError }
    self = switch error.map({ Int32($0.code) }) {
    case EPERM: .refused
    case EACCES: .noPermission
    case ENOENT, ENOTDIR, ENXIO, ENODEV: FileState(path: path) == .offline ? .offline : .missing
    default: .unreadable
    }
  }

  public func message(for name: String) -> String {
    switch self {
    case .refused:
      "Darkroom isn’t allowed to look into “\(name)”. To allow it, open System Settings > Privacy & Security > Files & Folders, and turn it on for Darkroom."
    case .noPermission: "You don’t have permission to open “\(name)”."
    case .missing: "“\(name)” was moved, renamed or deleted."
    case .offline: "The disk of “\(name)” isn’t connected."
    case .unreadable: "“\(name)” can’t be read."
    }
  }
}

/// a photo's file in a folder that is only looked at
struct BrowsedFile: Equatable, Sendable {
  let name: String
  var modified = Date.distantPast
  var size = 0
  /// in iCloud only: reading any of it would download it
  var isElsewhere = false
  /// as LibraryPhoto's
  var captured: Date?
  var aspect: Double?
  var orientation = Orientation.none

  /// the same file as it was read before
  func isSame(as other: BrowsedFile) -> Bool { (name, modified, size, isElsewhere) == (other.name, other.modified, other.size, other.isElsewhere) }
}

/// the photos of the folder that is looked at, and the ids by which the grid
/// knows those the library does not have: below 0, and a file's own as long as
/// the app runs. nothing here writes to the disk or the library
final class BrowsedFiles: Sendable {
  static let shared = BrowsedFiles()

  private struct State {
    var folder: String?
    var files: [String: BrowsedFile] = [:]
    var ids: [String: Int] = [:]
    var paths: [Int: String] = [:]
    /// of the files seen so far
    var orientations: [Int: Orientation] = [:]
    var elsewhere: Set<Int> = []
  }
  private let state = Mutex(State())

  func path(of photo: Int) -> String? { state.withLock { $0.paths[photo] } }

  func id(of path: String) -> Int { state.withLock { Self.id(of: path, &$0) } }

  private static func id(of path: String, _ s: inout State) -> Int {
    if let id = s.ids[path] { return id }
    let id = -1 - s.paths.count
    s.ids[path] = id
    s.paths[id] = path
    return id
  }

  /// what a thumbnail needs; nil for no such photo
  func look(_ photo: Int) -> (path: String, orientation: Orientation, isElsewhere: Bool)? {
    state.withLock { s in s.paths[photo].map { ($0, s.orientations[photo] ?? .none, s.elsewhere.contains(photo)) } }
  }

  /// another folder is looked at, or none
  func show(_ folder: String?) {
    state.withLock { if $0.folder != folder { ($0.folder, $0.files) = (folder, [:]) } }
  }

  func files(of folder: String) -> [String: BrowsedFile] { state.withLock { $0.folder == folder ? $0.files : [:] } }

  /// false: another folder is looked at by now
  @discardableResult func add(_ files: [BrowsedFile], to folder: String) -> Bool {
    state.withLock { s in
      guard s.folder == folder else { return false }
      for file in files {
        let path = (folder as NSString).appendingPathComponent(file.name)
        // another file by that name is another photo, with its own thumbnails
        if let last = s.files[file.name], !file.isSame(as: last) { s.ids[path] = nil }
        s.files[file.name] = file
        let id = Self.id(of: path, &s)
        s.orientations[id] = file.orientation
        if file.isElsewhere { s.elsewhere.insert(id) } else { s.elsewhere.remove(id) }
      }
      return true
    }
  }

  func drop(_ names: some Sequence<String>, from folder: String) {
    state.withLock { s in
      guard s.folder == folder else { return }
      for name in names { s.files[name] = nil }
    }
  }

  /// what the library has of the folder, and its other files
  func photos(in folder: String, library: [LibraryPhoto], by order: PhotoOrder) -> [LibraryPhoto] {
    let known = Set(library.map(\.name))
    let others = state.withLock { s in
      s.folder != folder ? [] : s.files.values.filter { !known.contains($0.name) }.map {
        LibraryPhoto(id: Self.id(of: (folder as NSString).appendingPathComponent($0.name), &s), folder: 0, name: $0.name, version: 0,
                     marks: PhotoMarks(), isEdited: false, captured: $0.captured, added: nil, aspect: $0.aspect)
      }
    }
    return others.isEmpty ? library : order.sorted(library + others)
  }
}

extension LibraryPhoto {
  /// false: it is in a folder that is only looked at (BrowsedFiles)
  public var isInLibrary: Bool { Self.isInLibrary(id) }
  public static func isInLibrary(_ photo: Int) -> Bool { photo >= 0 }
}

extension PhotoOrder {
  /// as dte_library_photos() sorts
  func sorted(_ photos: [LibraryPhoto]) -> [LibraryPhoto] {
    func rank(_ photo: LibraryPhoto) -> Double {
      switch key {
      // the library's has a last digit of its own
      case .captured: photo.captured.map { ($0.timeIntervalSince1970 * 1000).rounded() } ?? -.infinity
      case .added: photo.added?.timeIntervalSince1970 ?? -.infinity
      case .stars: photo.marks.flag == .reject ? -1 : Double(photo.marks.stars)
      case .name: 0
      }
    }
    return photos.map { (photo: $0, rank: rank($0)) }.sorted { a, b in
      if a.rank != b.rank { return descending ? a.rank > b.rank : a.rank < b.rank }
      if a.photo.name != b.photo.name {
        let isFirst = a.photo.name.utf8.lexicographicallyPrecedes(b.photo.name.utf8)
        return isFirst != descending
      }
      return (a.photo.version, a.photo.id) < (b.photo.version, b.photo.id)
    }.map(\.photo)
  }
}

/// reads folders, on the thread that calls: a disk can take long, or never
/// answer
enum FolderReading {
  /// for this one folder: macOS asks the user about some as they are listed
  private static func list(_ path: String, _ keys: [URLResourceKey]) throws(FolderTrouble) -> [URL] {
    do {
      return try FileManager.default.contentsOfDirectory(at: URL(filePath: path, directoryHint: .isDirectory), includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
    } catch { throw FolderTrouble(error, path: path) }
  }

  /// the folders in it, by name as the Finder sorts, and nothing of what they
  /// hold: not even whether they are empty. no packages, and no links
  static func folders(in path: String) throws(FolderTrouble) -> [String] {
    try list(path, [.isDirectoryKey]).filter { url in
      guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
      // told by the name alone where that is enough
      guard !url.pathExtension.isEmpty else { return true }
      if let type = UTType(filenameExtension: url.pathExtension, conformingTo: .directory), type.conforms(to: .package) { return false }
      return (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) != true
    }.map { (path as NSString).appendingPathComponent($0.lastPathComponent) }
      .sorted { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
  }

  /// the photos in it, not in its folders, without a look into any
  static func files(in path: String) throws(FolderTrouble) -> [BrowsedFile] {
    try list(path, [.isRegularFileKey, .isSymbolicLinkKey]).compactMap { url in
      let name = url.lastPathComponent
      guard PhotoFiles.isPhotoName(name) else { return nil }
      var s = stat()
      // a link's file is added by its own path, and is not in this folder
      guard lstat((path as NSString).appendingPathComponent(name), &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
      return BrowsedFile(name: name, modified: Date(timeIntervalSince1970: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9),
                         size: Int(s.st_size), isElsewhere: s.st_flags & UInt32(SF_DATALESS) != 0)
    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  /// with what the camera wrote: when, how large and which way up
  static func read(_ file: BrowsedFile, in folder: String) -> BrowsedFile {
    guard !file.isElsewhere else { return file }
    var file = file
    let path = (folder as NSString).appendingPathComponent(file.name)
    let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    let all = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, CGImageSourceGetPrimaryImageIndex($0), nil) } as? [CFString: Any]
    let exif = all?[kCGImagePropertyExifDictionary] as? [CFString: Any]
    file.orientation = Orientation(exif: all?[kCGImagePropertyOrientation] as? Int ?? 1)
    if let w = all?[kCGImagePropertyPixelWidth] as? Double, let h = all?[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 {
      file.aspect = file.orientation.swapsAxes ? h / w : w / h
    }
    let time = exif?[kCGImagePropertyExifDateTimeOriginal] as? String ?? PhotoLibrary.captureTime(of: path)
    file.captured = time.flatMap { date($0, exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String) }
    return file
  }

  /// "2026:12:24 23:59:59" as if it was GMT
  static func date(_ text: String, _ fraction: String? = nil) -> Date? {
    let parts = text.split { !$0.isNumber }.compactMap { Int($0) }
    guard parts.count >= 6, parts[0] > 0 else { return nil }
    var t = tm()
    (t.tm_year, t.tm_mon, t.tm_mday) = (Int32(clamping: parts[0] - 1900), Int32(clamping: parts[1] - 1), Int32(clamping: parts[2]))
    (t.tm_hour, t.tm_min, t.tm_sec) = (Int32(clamping: parts[3]), Int32(clamping: parts[4]), Int32(clamping: parts[5]))
    let part = fraction.flatMap { Double("0." + $0.trimmingCharacters(in: .whitespaces)) } ?? 0
    return Date(timeIntervalSince1970: Double(timegm(&t)) + part)
  }
}

extension Orientation {
  /// the camera's word for it, 1 to 8 (common/exif.cc's _exif_orientation_to_darktable)
  init(exif: Int) {
    let all: [Int32] = [0, Self.flipX, Self.flipX | Self.flipY, Self.flipY, Self.swapXY, Self.flipY | Self.swapXY,
                        Self.flipX | Self.flipY | Self.swapXY, Self.flipX | Self.swapXY]
    self.init(rawValue: all.indices.contains(exif - 1) ? all[exif - 1] : 0)
  }
}

/// the folder of this Mac whose photos are listed. it is read as it is chosen,
/// and never watched: macOS asks the user about some folders as they are read
@MainActor @Observable
public final class BrowsedFolder {
  public private(set) var path: String?
  public private(set) var isReading = false
  public private(set) var trouble: FolderTrouble?
  /// files came or went: the list is to be read again. the next ones are told
  /// of once it has been
  @ObservationIgnored public var onFiles: (() async -> Void)?

  private final class Run: Sendable {
    struct State { var isCanceled = false, isDone = false, hasNew = false, trouble: FolderTrouble? }
    let state = Mutex(State())
  }
  @ObservationIgnored private var run: Run?
  @ObservationIgnored private var telling: Task<Void, Never>?
  @ObservationIgnored private let files: BrowsedFiles
  /// a disk that does not answer holds up only its own folder
  private static let queue = DispatchQueue(label: "browsed-folder", qos: .userInitiated, attributes: .concurrent)

  public convenience init() { self.init(files: .shared) }
  init(files: BrowsedFiles) { self.files = files }

  /// again, for one that is shown: files that are as they were are not read
  /// anew
  public func show(_ path: String) {
    stop()
    let run = Run()
    self.run = run
    if self.path != path { self.path = path }
    if trouble != nil { trouble = nil }
    if !isReading { isReading = true }
    files.show(path)
    Self.queue.async { [files] in Self.read(path, files, run) }
    telling = Task { await tell(run) }
  }

  public func leave() {
    stop()
    files.show(nil)
    if path != nil { path = nil }
    if isReading { isReading = false }
    if trouble != nil { trouble = nil }
  }

  private func stop() {
    run?.state.withLock { $0.isCanceled = true }
    run = nil
    telling?.cancel()
  }

  /// its drive is gone: nothing asks the disk
  public func lostDisk() {
    guard let path else { return }
    stop()
    files.show(nil)
    files.show(path)
    isReading = false
    trouble = .offline
    Task { await onFiles?() }
  }

  /// files that were moved away, before the folder is read again
  public func drop(_ names: [String]) { if let path { files.drop(names, from: path) } }

  /// once it is read
  public func finished() async { while let telling, isReading { await telling.value } }

  private func tell(_ run: Run) async {
    var wait = Duration.milliseconds(50)
    while run === self.run {
      try? await Task.sleep(for: wait)
      guard run === self.run else { return }
      let now = run.state.withLock { s in
        defer { s.hasNew = false }
        return s
      }
      if now.hasNew || now.isDone { await onFiles?() }
      guard run === self.run else { return }
      if now.isDone {
        trouble = now.trouble
        isReading = false
        return
      }
      // the grid is laid out anew each time
      if now.hasNew { wait = .milliseconds(300) }
    }
  }

  private nonisolated static func read(_ path: String, _ files: BrowsedFiles, _ run: Run) {
    func isCanceled() -> Bool { run.state.withLock { $0.isCanceled } }
    defer { run.state.withLock { $0.isDone = true } }
    let found: [BrowsedFile]
    do { found = try FolderReading.files(in: path) } catch {
      run.state.withLock { $0.trouble = error }
      return
    }
    guard !isCanceled() else { return }
    let last = files.files(of: path)
    files.drop(Set(last.keys).subtracting(found.map(\.name)), from: path)
    let new = found.filter { file in last[file.name].map { !file.isSame(as: $0) } ?? true }
    // a few at a time: those by name first are there first
    let atOnce = 32
    for start in stride(from: 0, to: new.count, by: atOnce) {
      guard !isCanceled() else { return }
      let these = Array(new[start..<min(start + atOnce, new.count)])
      let read = Mutex<[BrowsedFile]>([])
      DispatchQueue.concurrentPerform(iterations: these.count) { i in
        let file = autoreleasepool { FolderReading.read(these[i], in: path) }
        read.withLock { $0.append(file) }
      }
      guard !isCanceled(), files.add(read.withLock { $0 }, to: path) else { return }
      run.state.withLock { $0.hasNew = true }
    }
  }
}
