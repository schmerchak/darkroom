import CDTEngine
import Foundation

/// what macOS says of a volume, to tell a memory card from a drive
public struct VolumeTraits: Equatable, Sendable {
  public var isRemovable = false
  public var isInternal = false
  public var isLocal = true
  /// a DCIM folder at its root, as every camera makes one
  public var hasDCIM = false

  public init(isRemovable: Bool = false, isInternal: Bool = false, isLocal: Bool = true, hasDCIM: Bool = false) {
    (self.isRemovable, self.isInternal, self.isLocal, self.hasDCIM) = (isRemovable, isInternal, isLocal, hasDCIM)
  }

  /// whether what is at `place`, its path within the volume, is on a card.
  /// the medium of most readers can be taken out, and an external drive's
  /// cannot. some fast cards come as a drive: there only what the camera
  /// wrote is a card's, as people keep photos on drives too
  public func isCard(at place: String) -> Bool {
    guard isLocal else { return false }
    if isRemovable { return true }
    let first = place.split(separator: "/").first?.uppercased()
    return !isInternal && hasDCIM && (first == nil || first == "DCIM")
  }
}

/// a memory card in the Mac
public struct Card: Hashable, Sendable {
  public let root: String
  public let name: String

  public init(root: String, name: String) { (self.root, self.name) = (root, name) }

  /// the card a file or folder is on; nil for any other disk. it asks the
  /// disk: from a worker
  public init?(of url: URL) {
    guard let path = PhotoFiles.realPath(url.path) else { return nil }
    let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeNameKey, .volumeIsRemovableKey, .volumeIsInternalKey, .volumeIsLocalKey]
    guard let values = try? URL(filePath: path).resourceValues(forKeys: keys),
          let root = (values.volume?.path).flatMap(PhotoFiles.realPath) else { return nil }
    var isDirectory: ObjCBool = false
    let hasDCIM = FileManager.default.fileExists(atPath: root + "/DCIM", isDirectory: &isDirectory) && isDirectory.boolValue
    let traits = VolumeTraits(isRemovable: values.volumeIsRemovable ?? false, isInternal: values.volumeIsInternal ?? false,
                              isLocal: values.volumeIsLocal ?? false, hasDCIM: hasDCIM)
    guard path.hasPrefix(root), traits.isCard(at: String(path.dropFirst(root.count))) else { return nil }
    self.init(root: root, name: values.volumeName ?? (root as NSString).lastPathComponent)
  }
}

/// a day as a camera's clock has it, in no time zone
public struct CaptureDay: Hashable, Comparable, Sendable {
  public let year, month, day: Int

  /// "2026:12:24 23:59:59". nil for a clock that was never set
  public init?(camera time: String) {
    let parts = time.prefix(10).split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
    guard time.count >= 10, parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2],
          year > 1900, (1...12).contains(month), (1...31).contains(day) else { return nil }
    (self.year, self.month, self.day) = (year, month, day)
  }

  /// where the Mac is: a card's file dates are the camera's clock too
  public init(_ date: Date, in zone: TimeZone = .current) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    (year, month, day) = (parts.year!, parts.month!, parts.day!)
  }

  /// "2026/2026-12-24", as Lightroom has them
  public var folder: String { String(format: "%04d/%04d-%02d-%02d", year, year, month, day) }

  public static func < (a: Self, b: Self) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }
}

public enum CardOrganize: String, Codable, CaseIterable, Sendable { case byDate, oneFolder }

public struct CardFile: Hashable, Sendable {
  public enum Kind: Int, Sendable { case raw, picture, sidecar }
  public let path: String
  public let size: Int64
  public let modified: Date
  public let kind: Kind
  public var name: String { (path as NSString).lastPathComponent }
}

/// what belongs together and keeps one name: a raw with its JPEG and their
/// .xmp files
public struct CardGroup: Hashable, Sendable {
  public let card: Card
  public let stem: String
  /// raws first, and the .xmp files last
  public let files: [CardFile]
  public let day: CaptureDay
  /// the day is the camera's, and not the file's
  public let isDated: Bool

  public var photos: [CardFile] { files.filter { $0.kind != .sidecar } }
  public var size: Int64 { files.reduce(0) { $0 + $1.size } }

  /// within the folder copied to; "" for that itself
  public func folder(_ organize: CardOrganize) -> String { organize == .byDate ? day.folder : "" }

  /// a file's name when others have the group's: "IMG_1-2.CR2". not with an
  /// underscore: darktable takes "IMG_1_02.CR2.xmp" for another edit of IMG_1
  public func name(of file: CardFile, number: Int) -> String {
    number == 1 ? file.name : "\(stem)-\(number)\(file.name.dropFirst(stem.count))"
  }
}

/// the photos on a card among files and folders, with what belongs to them
public struct CardFiles: Equatable, Sendable {
  public struct Folder: Equatable, Sendable, Identifiable {
    /// "2026/2026-12-24", or "" for the one folder
    public let path: String
    public let photos: Int
    public var id: String { path }
  }

  public private(set) var groups: [CardGroup] = []
  /// videos, sounds, pictures darktable does not read, and whatever else is no
  /// helper of a camera's: they stay on the card only
  public private(set) var others = 0
  /// folders that could not be looked into
  public private(set) var closed: [String] = []

  public var files: Int { groups.reduce(0) { $0 + $1.files.count } }
  public var photos: Int { groups.reduce(0) { $0 + $1.photos.count } }
  public var size: Int64 { groups.reduce(0) { $0 + $1.size } }

  /// the folders to come, with how many photos go into each
  public func folders(_ organize: CardOrganize) -> [Folder] {
    Dictionary(grouping: groups) { $0.folder(organize) }
      .map { path, groups in Folder(path: path, photos: groups.reduce(0) { $0 + $1.photos.count }) }
      .sorted { $0.path < $1.path }
  }

  init(groups: [CardGroup], others: Int = 0, closed: [String] = []) {
    (self.groups, self.others, self.closed) = (groups, others, closed)
  }

  /// it only reads the card. from a worker: that takes its time.
  /// - time: when a photo was taken, as its camera wrote it
  /// - progress: of how many photos the time is known
  public init(in urls: [URL], isCanceled: () -> Bool = { false }, time: (String) -> String? = PhotoLibrary.captureTime,
              progress: (Int, Int) -> Void = { _, _ in }) {
    // by folder
    var found: [String: Set<String>] = [:]
    final class Closed { var folders: [String] = [] }
    let closed = Closed()
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isPackageKey]
    func take(_ path: String) {
      found[(path as NSString).deletingLastPathComponent, default: []].insert((path as NSString).lastPathComponent)
    }
    for url in urls where !isCanceled() {
      guard let path = PhotoFiles.realPath(url.path) else {
        closed.folders.append(url.path)
        continue
      }
      let url = URL(filePath: path), values = try? url.resourceValues(forKeys: keys)
      guard values?.isDirectory == true else {
        take(path)
        for name in Self.companions(of: url) { take(url.deletingLastPathComponent().path + "/" + name) }
        continue
      }
      let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants]) { url, _ in
        closed.folders.append(url.path)
        return true
      }
      while let file = all?.nextObject() as? URL, !isCanceled() {
        guard let values = try? file.resourceValues(forKeys: keys) else {
          closed.folders.append(file.path)
          continue
        }
        if values.isRegularFile == true {
          take(file.path)
        } else if values.isPackage == true {
          // cameras' videos come in one
          others += 1
        }
      }
    }
    var roots: [String: Card?] = [:]
    var waiting: [(card: Card, stem: String, files: [CardFile])] = []
    for (folder, names) in found where !isCanceled() {
      let card = roots[folder] ?? Card(of: URL(filePath: folder))
      roots[folder] = .some(card)
      for (stem, names) in Self.groups(names, others: &others) {
        let files = names.compactMap { name -> CardFile? in
          let path = folder + "/" + name
          var there = stat()
          guard stat(path, &there) == 0 else {
            closed.folders.append(path)
            return nil
          }
          let modified = Date(timeIntervalSince1970: Double(there.st_mtimespec.tv_sec) + Double(there.st_mtimespec.tv_nsec) / 1e9)
          return CardFile(path: path, size: Int64(there.st_size), modified: modified, kind: Self.kind(name))
        }.sorted { ($0.kind.rawValue, $0.name) < ($1.kind.rawValue, $1.name) }
        guard files.contains(where: { $0.kind != .sidecar }) else { continue }
        waiting.append((card ?? Card(root: folder, name: (folder as NSString).lastPathComponent), stem, files))
      }
    }
    // one order each time, so that a second run numbers as the first did
    let order = PhotoFiles.sorted(waiting.map { $0.files[0].path }).enumerated()
    let place = Dictionary(uniqueKeysWithValues: order.map { ($1, $0) })
    waiting.sort { place[$0.files[0].path]! < place[$1.files[0].path]! }
    for (i, group) in waiting.enumerated() {
      guard !isCanceled() else { break }
      progress(i, waiting.count)
      let photos = group.files.filter { $0.kind != .sidecar }
      var day: CaptureDay?
      for photo in photos where day == nil { day = time(photo.path).flatMap(CaptureDay.init(camera:)) }
      groups.append(CardGroup(card: group.card, stem: group.stem, files: group.files,
                              day: day ?? CaptureDay(photos[0].modified), isDated: day != nil))
    }
    self.closed = closed.folders.sorted()
  }

  /// JPEG and HEIF, which cameras write beside a raw
  private static let besideRaw: Set<String> = ["jpg", "jpeg", "hif", "heif", "heic"]
  private static let pictures = besideRaw.union(["png", "tif", "tiff", "webp", "avif", "jxl", "gif", "bmp"])

  /// what cameras write for themselves: thumbnails, lists of clips, settings,
  /// places. what is not here is told of, as macOS does not know every video.
  /// .lrv and .lrf are small copies of videos. no ending: Windows' own
  private static let helpers: Set<String> = [
    "", "bdm", "bim", "bin", "bnp", "cif", "cpf", "cpi", "ctg", "dat", "db", "dsc", "idx", "ind", "ini", "inp", "int", "list", "log",
    "lrf", "lrv", "lst", "moi", "mpl", "mrk", "ppn", "rmd", "sav", "scr", "smi", "srt", "tdt", "thm", "tid", "txt", "url", "xml",
  ]

  private static func ending(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }
  private static func stem(_ name: String) -> String { (name as NSString).deletingPathExtension }

  static func kind(_ name: String) -> CardFile.Kind {
    ending(name) == "xmp" ? .sidecar : pictures.contains(ending(name)) ? .picture : .raw
  }

  /// the stem of the photos a sidecar can belong to: of "a.cr2.xmp" and
  /// "a.xmp" a, and of "a_01.cr2.xmp", another edit, a too
  private static func stems(ofSidecar name: String) -> [String] {
    let inner = stem(name), own = PhotoFiles.isPhotoName(inner) ? stem(inner) : inner
    let first = own.replacing(/_\d\d+$/, with: "")
    return first == own ? [own] : [own, first]
  }

  /// names of one folder by what belongs together. cards tell no case apart
  static func groups(_ names: Set<String>, others: inout Int) -> [String: [String]] {
    var groups: [String: [String]] = [:]
    // the name as its first photo spells it
    var stems: [String: String] = [:]
    for name in names.sorted() where !name.hasPrefix(".") && ending(name) != "xmp" {
      if PhotoFiles.isPhotoName(name) {
        let key = stem(name).lowercased()
        stems[key] = stems[key] ?? stem(name)
        groups[stems[key]!, default: []].append(name)
      } else if !helpers.contains(ending(name)) {
        others += 1
      }
    }
    for name in names.sorted() where !name.hasPrefix(".") && ending(name) == "xmp" {
      if let own = Self.stems(ofSidecar: name).lazy.compactMap({ stems[$0.lowercased()] }).first { groups[own]!.append(name) }
    }
    return groups
  }

  /// what goes along with a photo chosen by itself
  private static func companions(of photo: URL) -> [String] {
    let name = photo.lastPathComponent
    guard PhotoFiles.isPhotoName(name),
          let names = try? FileManager.default.contentsOfDirectory(atPath: photo.deletingLastPathComponent().path) else { return [] }
    var others = 0
    let group = groups(Set(names), others: &others).values.first { $0.contains(name) } ?? []
    return group.filter { other in
      switch kind(other) {
      case .raw: false
      case .picture: kind(name) == .raw && besideRaw.contains(ending(other))
      case .sidecar:
        // another photo's own stays with that
        !PhotoFiles.isPhotoName(stem(other)) || ending(stem(other)) == ending(name) || kind(name) == .raw
      }
    }
  }
}
