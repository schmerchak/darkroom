import Darwin
import Foundation
import Observation

/// where the sidebar's This Mac begins. a test's app is given folders of its
/// own home: it never looks into the user's
public struct MacRoots: Sendable {
  public let home: String
  /// nil: the drives macOS has mounted
  let drivesIn: String?

  /// the user's home, also where the app was given another one for its library.
  /// a test's is the one it was given (TestHome)
  public static func of(_ environment: [String: String], home: String = NSHomeDirectory()) -> MacRoots {
    let user = TestHome.isTest(environment) ? nil : getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) }
    let home = PhotoFiles.realPath(user ?? home) ?? user ?? home
    return MacRoots(home: home, drivesIn: TestHome.isTest(environment) ? (home as NSString).appendingPathComponent(TestHome.drives) : nil)
  }

  /// asks each drive for its name: from a worker
  func drives() -> [(path: String, name: String)] {
    if let drivesIn { return ((try? FolderReading.folders(in: drivesIn)) ?? []).map { ($0, ($0 as NSString).lastPathComponent) } }
    // the startup disk has the home, and is not listed apart
    return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeLocalizedNameKey], options: .skipHiddenVolumes) ?? [])
      .filter { $0.path.hasPrefix("/Volumes/") }
      .map { ($0.path, (try? $0.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? $0.lastPathComponent) }
      .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
  }
}

/// a row of This Mac
@MainActor @Observable
public final class MacFolder: Identifiable {
  public enum Kind: Sendable { case home, pictures, drive, folder }
  public nonisolated let path: String
  public nonisolated let name: String
  public nonisolated let kind: Kind
  /// the row at the top it is under: a folder can be reached from two
  nonisolated let root: String
  /// the folders in it. nil: it was not opened yet, and nothing is known of it
  public fileprivate(set) var folders: [MacFolder]?
  public fileprivate(set) var isOpen = false
  public fileprivate(set) var trouble: FolderTrouble?
  /// its disk takes a while
  public fileprivate(set) var isSlow = false
  /// counts the times it was opened
  @ObservationIgnored fileprivate var asked = 0

  public nonisolated var source: PhotoSource { .mac(path: path, root: root) }

  /// it has a triangle: that it has no folders is known once it was opened
  public var canOpen: Bool { folders?.isEmpty != true || trouble != nil }

  init(path: String, name: String? = nil, kind: Kind = .folder, root: String? = nil) {
    self.path = path
    self.name = name ?? (path as NSString).lastPathComponent
    self.kind = kind
    self.root = root ?? path
  }
}

/// home, Pictures and the drives, and the folders in them as far as the user
/// has opened them. a folder is read as it is opened, on a worker, and never
/// before: macOS asks the user about some
@MainActor @Observable
public final class MacFolders {
  public private(set) var roots: [MacFolder] = []
  @ObservationIgnored private let start: MacRoots
  @ObservationIgnored private let list: @Sendable (String) throws(FolderTrouble) -> [String]
  @ObservationIgnored private var asked = 0
  /// a disk that does not answer holds up only its own folders
  private static let queue = DispatchQueue(label: "mac-folders", qos: .userInitiated, attributes: .concurrent)

  public convenience init(_ start: MacRoots) { self.init(start, list: FolderReading.folders) }

  init(_ start: MacRoots, list: @escaping @Sendable (String) throws(FolderTrouble) -> [String]) {
    (self.start, self.list) = (start, list)
    let user = (start.home as NSString).lastPathComponent
    let pictures = (start.home as NSString).appendingPathComponent("Pictures")
    // the library knows a folder by its path without links
    roots = [MacFolder(path: start.home, name: user, kind: .home),
             MacFolder(path: PhotoFiles.realPath(pictures) ?? pictures, name: "Pictures", kind: .pictures)]
  }

  /// at the start, and as one comes or goes. those that stay keep what is open
  public func readDrives() async {
    asked += 1
    let mine = asked, start = start
    let drives = await Self.queue.run { start.drives() }
    guard mine == asked else { return }
    let last = Dictionary(roots.map { ($0.path, $0) }) { a, _ in a }
    let next = roots.filter { $0.kind != .drive } + drives.map { path, name in
      last[path].flatMap { $0.name == name ? $0 : nil } ?? MacFolder(path: path, name: name, kind: .drive)
    }
    if !next.elementsEqual(roots, by: ===) { roots = next }
  }

  /// the drive a folder is on is there, or it is on none
  public func hasDrive(of path: String) -> Bool {
    let drives = start.drivesIn ?? "/Volumes"
    return !path.hasPrefix(drives + "/") || roots.contains { $0.kind == .drive && (path == $0.path || path.hasPrefix($0.path + "/")) }
  }

  public func open(_ folder: MacFolder) async {
    folder.isOpen = true
    folder.asked += 1
    let mine = folder.asked, path = folder.path, list = list
    let slow = Task {
      try? await Task.sleep(for: .milliseconds(400))
      if !Task.isCancelled, mine == folder.asked { folder.isSlow = true }
    }
    let read = await Self.queue.run { () -> Result<[String], FolderTrouble> in Result { () throws(FolderTrouble) in try list(path) } }
    slow.cancel()
    guard mine == folder.asked else { return }
    if folder.isSlow { folder.isSlow = false }
    switch read {
    case .success(let paths):
      let last = Dictionary((folder.folders ?? []).map { ($0.path, $0) }) { a, _ in a }
      folder.folders = paths.map { last[$0] ?? MacFolder(path: $0, root: folder.root) }
      folder.trouble = nil
    case .failure(let trouble):
      folder.folders = []
      folder.trouble = trouble
    }
  }

  public func close(_ folder: MacFolder) { folder.isOpen = false }

  /// the rows as they show, from the top
  public var rows: [MacFolder] {
    func rows(_ folder: MacFolder) -> [MacFolder] { [folder] + (folder.isOpen ? (folder.folders ?? []).flatMap(rows) : []) }
    return roots.flatMap(rows)
  }

  /// nil: no folder of This Mac, or one in a closed folder
  public func row(of source: PhotoSource) -> (folder: MacFolder, tree: TreeRow<PhotoSource>)? {
    func find(_ folders: [MacFolder], in parent: MacFolder?) -> (MacFolder, TreeRow<PhotoSource>)? {
      for folder in folders {
        if folder.source == source {
          return (folder, TreeRow(canOpen: folder.canOpen, isOpen: folder.isOpen, parent: parent?.source, first: folder.folders?.first?.source))
        }
        if folder.isOpen, let found = find(folder.folders ?? [], in: folder) { return found }
      }
      return nil
    }
    guard case .mac = source else { return nil }
    return find(roots, in: nil)
  }
}
