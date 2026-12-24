import CDTEngine
import Darwin
import Foundation

/// the photos among files and folders, subfolders included. what is hidden, in
/// a package such as a Photos library, or nothing darktable reads is passed
/// over
public struct PhotoFiles: Equatable, Sendable {
  /// their real paths, folder by folder and by name: a file reached two ways
  /// is there once
  public private(set) var paths: [String] = []
  /// what was asked for and could not be reached, and folders that could not
  /// be looked into
  public private(set) var closed: [String] = []

  /// from a worker: a disk can be slow
  public init(in urls: [URL], isCanceled: () -> Bool = { false }) {
    var found: Set<String> = []
    // the enumerator keeps its handler
    final class Closed { var paths: [String] = [] }
    let closed = Closed()
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .isPackageKey]
    func take(_ url: URL) {
      guard Self.isPhotoName(url.lastPathComponent), let path = Self.realPath(url.path) else { return }
      found.insert(path)
    }
    for url in urls {
      guard !isCanceled() else { break }
      // the enumerator does not follow a link it is given
      guard let path = Self.realPath(url.path) else {
        closed.paths.append(url.path)
        continue
      }
      let url = URL(filePath: path)
      let values = try? url.resourceValues(forKeys: keys)
      guard values?.isDirectory == true else {
        take(url)
        continue
      }
      guard values?.isPackage != true else { continue }
      let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants]) { url, _ in
        closed.paths.append(url.path)
        return true
      }
      while let file = files?.nextObject() as? URL, !isCanceled() {
        guard let values = try? file.resourceValues(forKeys: keys) else { continue }
        if values.isRegularFile == true {
          take(file)
        } else if values.isSymbolicLink == true, let target = Self.realPath(file.path) {
          var isDirectory: ObjCBool = false
          if FileManager.default.fileExists(atPath: target, isDirectory: &isDirectory), !isDirectory.boolValue { take(file) }
        }
      }
    }
    paths = Self.sorted(found)
    self.closed = closed.paths
  }

  /// as the Finder sorts, a folder's together
  static func sorted(_ paths: some Sequence<String>) -> [String] {
    let known = paths.map { (path: $0, folder: ($0 as NSString).deletingLastPathComponent) }
    return known.sorted { a, b in
      let (x, y) = a.folder == b.folder ? (a.path, b.path) : (a.folder, b.folder)
      return x.localizedStandardCompare(y) == .orderedAscending
    }.map(\.path)
  }

  /// whether darktable reads files of such a name
  public static func isPhotoName(_ name: String) -> Bool { !name.hasPrefix(".") && dte_is_photo_name(name) != 0 }

  /// without links, as the disk spells it: /tmp is /private/tmp. nil for
  /// nothing there
  public static func realPath(_ path: String) -> String? {
    guard let real = realpath(path, nil) else { return nil }
    defer { free(real) }
    return String(cString: real)
  }
}
