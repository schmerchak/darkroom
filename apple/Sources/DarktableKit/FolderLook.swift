import Darwin
import Foundation

/// what is in some folders now, and below them. it asks for nothing: what
/// macOS would ask the user about is left alone, unless the user asks for it
struct FolderLook: Sendable {
  struct Place: Equatable, Sendable {
    let path: String
    /// the user is there to answer
    let asks: Bool
  }
  struct File: Equatable, Sendable {
    let path: String
    let key: String
    var file: FileID
    /// its name or what is in it, whatever date it was given
    let changed: Date
    /// in iCloud only: reading it would download it
    let isAway: Bool
  }

  private(set) var files: [File] = []
  /// folders that were looked into, by key
  private(set) var seen: Set<String> = []
  /// folders that were not
  private(set) var closed: [String] = []
  /// what macOS asks about, by GuardedFolders.root(of:)
  private(set) var entered: Set<String> = [], refused: Set<String> = []

  /// from a worker. nil: canceled
  /// - own: the app's folder, whose pictures are no photos
  init?(in places: [Place], keys: FolderKeys, guarded: GuardedFolders, allowed: [String: String], own: String, isCanceled: () -> Bool) {
    let own = keys.key(own), values: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isPackageKey]
    for place in places {
      guard let root = PhotoFiles.realPath(place.path) else { continue }
      var waiting = [root]
      func mayEnter(_ folder: String) -> Bool { place.asks || guarded.root(of: folder).map { allowed[$0] == guarded.identity } ?? true }
      // a card's photos are copied, or added by hand
      guard mayEnter(root), Card(of: URL(filePath: root)) == nil else { continue }
      while let folder = waiting.popLast() {
        guard !isCanceled() else { return nil }
        let key = keys.key(folder)
        guard key != own, !seen.contains(key) else { continue }
        let guardedBy = guarded.root(of: folder)
        var here = stat()
        guard mayEnter(folder), lstat(folder, &here) == 0, here.st_flags & Self.isAway == 0 else {
          closed.append(folder)
          continue
        }
        let all: [URL]
        do {
          all = try FileManager.default.contentsOfDirectory(at: URL(filePath: folder), includingPropertiesForKeys: Array(values), options: .skipsHiddenFiles)
        } catch {
          closed.append(folder)
          if let guardedBy, (error as NSError).code == NSFileReadNoPermissionError { refused.insert(guardedBy) }
          continue
        }
        seen.insert(key)
        if let guardedBy { entered.insert(guardedBy) }
        for url in all {
          guard let its = try? url.resourceValues(forKeys: values) else { continue }
          let path = (folder == "/" ? "" : folder) + "/" + url.lastPathComponent
          var there = stat()
          if its.isRegularFile == true {
            guard PhotoFiles.isPhotoName(url.lastPathComponent), lstat(path, &there) == 0 else { continue }
            files.append(File(path: path, key: keys.key(ofFile: path), file: FileID(there),
                              changed: Date(timeIntervalSince1970: Double(there.st_ctimespec.tv_sec) + Double(there.st_ctimespec.tv_nsec) / 1e9),
                              isAway: there.st_flags & Self.isAway != 0))
          } else if its.isDirectory == true, its.isPackage != true, lstat(path, &there) == 0 {
            // another disk is a folder of its own to the user
            if there.st_dev == here.st_dev { waiting.append(path) } else { closed.append(path) }
          }
        }
      }
    }
    // once is enough: one row may be asked for, and another not
    closed.removeAll { seen.contains(keys.key($0)) }
    refused.subtract(entered)
  }

  private static let isAway = UInt32(SF_DATALESS)
}
