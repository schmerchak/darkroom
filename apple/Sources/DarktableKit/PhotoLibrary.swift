import CDTEngine
import Foundation

/// a folder the library has photos of, as darktable keeps it: only those right
/// in it are its. the sidebar's are SavedFolder
public struct LibraryFolder: Identifiable, Equatable, Sendable {
  public let id: Int
  public let path: String
  /// how many photos the library has of it
  public let count: Int

  public var name: String { (path as NSString).lastPathComponent }
}

public struct LibraryPhoto: Identifiable, Equatable, Sendable {
  public let id: Int
  /// its LibraryFolder's id
  public let folder: Int
  /// the file's name
  public let name: String
  /// 0, or a duplicate's number
  public let version: Int
  public internal(set) var marks: PhotoMarks
  public let isEdited: Bool
  /// what the camera's clock showed, to be formatted as GMT: it tells no
  /// time zone
  public let captured: Date?
  public let added: Date?
  /// its width over its height as the edit leaves it, as far as the library
  /// knows; nil if it does not
  public internal(set) var aspect: Double?
  /// false: `aspect` is of the photo before an edit that may crop it
  /// (PhotoLibrary.measure)
  public internal(set) var isMeasured = true
}

/// a row of the navigator's library part
public enum PhotoSource: Hashable, Codable, Sendable {
  case all, picked, rejected
  /// in the last 30 days
  case recentlyAdded
  /// with so many stars or more, and not rejected
  case rated(Int)
  /// captured in it, by the camera's clock
  case year(Int)
  case month(year: Int, month: Int)
  /// a folder's path: all in it and below it, by whatever way the library has them
  case folder(String)
  /// a PhotoAlbum's id
  case album(Int)
  /// added from one moment to another, those of `photos` (runs of ids, in
  /// order; nil for all): the last import
  case added(from: Date, to: Date, photos: [ClosedRange<Int>]? = nil)

  static let recentDays = 30.0
  /// as the sidebar lists them
  public static let ratings = (1...PhotoMarks.ratings.upperBound).reversed().map(PhotoSource.rated)
}

extension PhotoSource {
  /// what it is called; empty for one that the library names
  public var title: String {
    switch self {
    case .all: "All Photos"
    case .picked: "Picked"
    case .rejected: "Rejected"
    case .recentlyAdded: "Recently Added"
    case .rated(PhotoMarks.ratings.upperBound): "\(PhotoMarks.ratings.upperBound) Stars"
    case .rated(let stars): "\(stars) \(stars == 1 ? "Star" : "Stars") or More"
    case .year(let year): String(year)
    case .month(let year, let month): PhotoYear.name(ofMonth: month, in: year)
    case .folder, .album: ""
    case .added: "Last Import"
    }
  }
}

public struct PhotoOrder: Hashable, Codable, Sendable {
  public enum Key: Int, CaseIterable, Codable, Sendable {
    case captured, name, added, stars

    public var title: String {
      switch self {
      case .captured: "Capture Time"
      case .name: "File Name"
      case .added: "Date Added"
      case .stars: "Rating"
      }
    }
  }
  public var key: Key
  public var descending: Bool

  public init(key: Key = .captured, descending: Bool = false) {
    (self.key, self.descending) = (key, descending)
  }

  /// in the user's defaults
  public static let storeKey = "photoOrder"
  public var stored: String { (descending ? "-" : "") + String(describing: key) }
  public init?(stored: String?) {
    guard let stored, let key = Key.allCases.first(where: { stored.hasSuffix(String(describing: $0)) }) else { return nil }
    self.init(key: key, descending: stored.hasPrefix("-"))
    guard self.stored == stored else { return nil }
  }

  /// by another key: the best rated come first, all else from its start
  public func by(_ key: Key) -> PhotoOrder { key == self.key ? self : PhotoOrder(key: key, descending: key == .stars) }

  /// what the direction is called
  public func title(descending: Bool) -> String {
    switch key {
    case .captured, .added: descending ? "Newest First" : "Oldest First"
    case .name: descending ? "Z to A" : "A to Z"
    case .stars: descending ? "Most Stars First" : "Fewest Stars First"
    }
  }
}

/// what darktable's library holds, read off the main thread: a list can
/// wait behind a save, and a folder's disk can take seconds to answer
public enum PhotoLibrary {
  private static let queue = DispatchQueue(label: "photo-library", qos: .userInitiated)
  /// a disk that does not answer holds up only these
  private static let disks = DispatchQueue(label: "photo-library.disks", qos: .userInitiated)

  /// by path
  public static func folders() async -> [LibraryFolder] { await queue.run { readFolders() } }

  /// from a worker
  static func readFolders() -> [LibraryFolder] {
    var count: Int32 = 0
    guard let list = dte_library_folders(&count) else { return [] }
    defer { dte_folders_free(list, count) }
    return UnsafeBufferPointer(start: list, count: Int(count)).map {
      LibraryFolder(id: Int($0.id), path: String(cString: $0.path), count: Int($0.count))
    }
  }

  /// the sidebar's rows
  public static func rows(of saved: SavedFolders) async -> [SavedFolder] { await queue.run { saved.rows(of: readFolders()) } }

  /// the ids of those of the library's folders that are in one, or are it
  private static func folders(in path: String) -> [Int32] {
    let keys = FolderKeys(), key = keys.key(path)
    return readFolders().filter { FolderKeys.isWithin(keys.key($0.path), key) }.map { Int32($0.id) }
  }

  /// by name, as the Finder sorts
  public static func albums() async -> [PhotoAlbum] {
    await queue.run {
      var count: Int32 = 0
      guard let list = dte_library_albums(&count) else { return [] }
      defer { dte_albums_free(list, count) }
      return UnsafeBufferPointer(start: list, count: Int(count)).map {
        PhotoAlbum(id: Int($0.id), name: String(cString: $0.name), count: Int($0.count))
      }.sorted {
        let order = $0.name.localizedStandardCompare($1.name)
        return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
      }
    }
  }

  /// the years and months with photos, the latest first
  public static func years() async -> [PhotoYear] {
    await queue.run {
      var count: Int32 = 0
      guard let list = dte_library_months(&count) else { return [] }
      defer { dte_months_free(list) }
      return PhotoYear.years(of: UnsafeBufferPointer(start: list, count: Int(count)).map {
        PhotoYear.Month(year: Int($0.year), month: Int($0.month), count: Int($0.count))
      })
    }
  }

  /// the pictures saved for photos that have left the library. undo needs them
  /// no more once the app has ended, so this is for a launch. a library that
  /// tells of no photo at all may not have been read
  public static func sweep(pictures folders: [URL]) async {
    let stores = folders.flatMap { folder in ["jpg", "heic"].map { ThumbnailStore(directory: folder, limit: .max, type: $0) } }
    await ThumbnailStore.sweep(stores) { await ids() }
  }

  /// of all photos
  static func ids() async -> Set<Int> {
    await queue.run {
      var count: Int32 = 0
      guard let list = dte_library_ids(&count) else { return [] }
      defer { dte_free(list) }
      return Set(UnsafeBufferPointer(start: list, count: Int(count)).map(Int.init))
    }
  }

  /// how many photos each source has
  public static func counts(of sources: [PhotoSource], now: Date = .now) async -> [PhotoSource: Int] {
    await queue.run {
      let counts = dte_library_counts(query(.recentlyAdded, now).1)
      func count(_ source: PhotoSource) -> Int {
        switch source {
        case .all: Int(counts.all)
        case .picked: Int(counts.picked)
        case .rejected: Int(counts.rejected)
        case .recentlyAdded: Int(counts.added_since)
        case .rated(let stars): withUnsafeBytes(of: counts.rated) { Int($0.bindMemory(to: Int32.self)[stars - 1]) }
        case .year, .month, .folder, .album, .added: read(source, PhotoOrder(), now).count
        }
      }
      return Dictionary(uniqueKeysWithValues: sources.map { ($0, count($0)) })
    }
  }

  private static func query(_ source: PhotoSource, _ now: Date) -> (Int32, Int64) {
    switch source {
    // read() finds them otherwise
    case .folder, .all: (Int32(DTE_PHOTOS_ALL), 0)
    case .picked: (Int32(DTE_PHOTOS_PICKED), 0)
    case .rejected: (Int32(DTE_PHOTOS_REJECTED), 0)
    case .recentlyAdded: (Int32(DTE_PHOTOS_ADDED_SINCE), Int64(now.timeIntervalSince1970 - PhotoSource.recentDays * 86400))
    case .rated(let stars): (Int32(DTE_PHOTOS_RATED), Int64(stars))
    case .year(let year): (Int32(DTE_PHOTOS_YEAR), Int64(year))
    case .month(let year, let month): (Int32(DTE_PHOTOS_MONTH), Int64(year * 100 + month))
    case .album(let id): (Int32(DTE_PHOTOS_ALBUM), Int64(id))
    // whole seconds: read() has the rest
    case .added(let from, _, _): (Int32(DTE_PHOTOS_ADDED_SINCE), Int64(from.timeIntervalSince1970.rounded(.down)))
    }
  }

  public static func photos(in source: PhotoSource, by order: PhotoOrder = PhotoOrder(),
                            now: Date = .now) async -> [LibraryPhoto] {
    await queue.run { read(source, order, now) }
  }

  private static func read(_ source: PhotoSource, _ order: PhotoOrder, _ now: Date) -> [LibraryPhoto] {
    if case .folder(let path) = source { return read(.all, order, now, in: folders(in: path)) }
    return read(source, order, now, in: nil)
  }

  /// `folders`: instead of the source
  private static func read(_ source: PhotoSource, _ order: PhotoOrder, _ now: Date, in folders: [Int32]?) -> [LibraryPhoto] {
    let (kind, value) = query(source, now)
    let sort = switch order.key {
    case .captured: DTE_SORT_CAPTURED
    case .name: DTE_SORT_NAME
    case .added: DTE_SORT_ADDED
    case .stars: DTE_SORT_STARS
    }
    var count: Int32 = 0
    let read = folders.map { dte_library_photos_of($0, Int32($0.count), Int32(sort), order.descending ? 1 : 0, &count) }
      ?? dte_library_photos(kind, value, Int32(sort), order.descending ? 1 : 0, &count)
    guard let list = read else { return [] }
    defer { dte_photos_free(list, count) }
    func date(_ seconds: Double) -> Date? {
      seconds == DTE_NO_TIME ? nil : Date(timeIntervalSince1970: seconds)
    }
    let photos = UnsafeBufferPointer(start: list, count: Int(count)).map {
      LibraryPhoto(id: Int($0.id), folder: Int($0.folder), name: String(cString: $0.name),
                   version: Int($0.version), marks: PhotoMarks($0.marks), isEdited: $0.edited != 0,
                   captured: date($0.captured), added: date($0.added),
                   aspect: $0.aspect > 0 ? $0.aspect : nil, isMeasured: $0.measured != 0)
    }
    guard case .added(let from, let to, let runs) = source else { return photos }
    let ids = runs.map { $0.reduce(into: IndexSet()) { $0.insert(integersIn: $1) } }
    return photos.filter { photo in photo.added.map { $0 >= from && $0 <= to } ?? false && ids?.contains(photo.id) ?? true }
  }

  /// adds a photo where it is, with what a sidecar beside it says, and writes
  /// nothing there. it can wait for the library and the disk: from a worker
  public static func add(_ path: String) -> AddOutcome {
    var photo: Int32 = 0, folder: Int32 = 0
    switch Int(dte_library_add(path, &photo, &folder)) {
    case DTE_ADD_ADDED: return .added(photo: Int(photo), folder: Int(folder))
    case DTE_ADD_KNOWN: return .known(photo: Int(photo), folder: Int(folder))
    case DTE_ADD_NO_PHOTO: return .failed("It can’t be read as a photo.")
    case DTE_ADD_NO_ACCESS: return .failed("You don’t have permission to read it.")
    case DTE_ADD_MISSING: return .failed("It is no longer there.")
    default: return .failed(notWritten)
    }
  }
  static let notWritten = "The library could not be written."

  /// the keys of its photos' files. from a worker
  static func fileKeys(_ keys: FolderKeys) -> Set<String> { Set(files().map { keys.key(ofFile: $0.path) }) }

  /// where each photo's file is, as the library has it: also those that are
  /// gone. from a worker
  static func files() -> [PhotoFile] {
    let folders = Dictionary(uniqueKeysWithValues: readFolders().map { ($0.id, $0.path) })
    return read(.all, PhotoOrder(key: .name), .now, in: nil).compactMap { photo in
      folders[photo.folder].map { PhotoFile(photo: photo.id, path: $0 + "/" + photo.name) }
    }
  }

  /// when a photo was taken, "2026:12:24 23:59:59", as its camera wrote it.
  /// it need not be in the library; the engine has to be started. it reads
  /// the disk: from a worker
  public static func captureTime(of path: String) -> String? {
    var time = [CChar](repeating: 0, count: Int(DTE_TIME_LENGTH))
    guard dte_capture_time(path, &time) != 0 else { return nil }
    return String(decoding: time.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
  }

  /// when a photo of the library was taken: its camera's clock, as if that was in
  /// Greenwich. from a worker
  static func recordedTime(of photo: Int) -> Date? { read(.all, PhotoOrder(key: .name), .now, in: nil).first { $0.id == photo }?.captured }

  /// the same of what captureTime() tells
  static func date(_ time: String) -> Date? {
    let format = DateFormatter()
    (format.locale, format.timeZone, format.dateFormat) = (Locale(identifier: "en_US_POSIX"), .gmt, "yyyy:MM:dd HH:mm:ss")
    return format.date(from: time)
  }

  /// a photo's file; nil for no such photo. it waits for a write to the
  /// library: off the main thread
  public static func path(of photo: Int) -> String? {
    var look = dte_look()
    guard dte_photo_look(Int32(photo), &look) != 0 else { return nil }
    defer { dte_look_free(&look) }
    return String(cString: look.path)
  }

  /// works out a photo's proportions from its edit, and the library keeps
  /// them; nil if it cannot be read. it decodes the photo: from a worker
  public static func measure(_ photo: Int) -> Double? {
    let aspect = dte_photo_measure(Int32(photo))
    return aspect > 0 ? aspect : nil
  }

  /// how large the photo is in full (dte_look); nil if it was never read. as
  /// path(of:)
  public static func fullSize(of photo: Int) -> CGSize? {
    var look = dte_look()
    guard dte_photo_look(Int32(photo), &look) != 0 else { return nil }
    defer { dte_look_free(&look) }
    return look.width > 0 && look.height > 0 ? CGSize(width: Int(look.width), height: Int(look.height)) : nil
  }

  /// whether its file can be read now. as path(of:), and it asks the disk
  public static func state(of photo: Int) -> FileState { path(of: photo).map { FileState(path: $0) } ?? .missing }

  /// the file is the photo's, by whatever way: off the main thread
  public static func isFile(_ path: String, of photo: Int) -> Bool {
    var one = stat(), other = stat()
    guard let own = self.path(of: photo), stat(path, &one) == 0, stat(own, &other) == 0 else { return false }
    return one.st_dev == other.st_dev && one.st_ino == other.st_ino
  }

  /// whether each folder can be read now
  public static func states(of folders: [SavedFolder]) async -> [SavedFolder.ID: FileState] {
    await disks.run {
      Dictionary(folders.map { ($0.id, FileState(path: $0.path)) }, uniquingKeysWith: { a, _ in a })
    }
  }
}

extension DispatchQueue {
  /// what `work` returns, run on the queue
  func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { done in async { done.resume(returning: work()) } }
  }
}

/// ten times a second at most, the first a tenth from its making: more
/// often no one could read what it paces
struct Pace {
  private var last = ContinuousClock.now

  mutating func isTime() -> Bool {
    guard .now - last > .milliseconds(100) else { return false }
    last = .now
    return true
  }
}

/// a photo's file, or its folder
public enum FileState: Sendable, Equatable {
  case present
  /// gone from a disk that is there
  case missing
  /// on a disk that is not connected
  case offline

  /// it asks the disk: off the main thread
  init(path: String, volumes: String = "/Volumes") {
    if FileManager.default.fileExists(atPath: path) { self = .present; return }
    let parts = path.dropFirst(volumes.count).split(separator: "/")
    let mounted = path.hasPrefix(volumes + "/") && !parts.isEmpty
      ? FileManager.default.fileExists(atPath: volumes + "/" + parts[0]) : true
    self = mounted ? .missing : .offline
  }
}
