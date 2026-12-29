import Darwin
import Foundation

/// one folder has one key, by whatever way and in whatever spelling it is
/// reached: links, the case of letters where the disk makes nothing of it, and
/// the two ways to write an accent. keys are only for comparing, and only with
/// others of the same FolderKeys: a disk that comes or goes can change them. it
/// asks the disk, so from a worker, and a server only for what it says itself
public final class FolderKeys {
  private struct Known {
    let key: String
    let isCased: Bool
  }
  private var known: [String: Known] = [:]
  /// where servers are mounted: one that does not answer would hold up all
  private let servers: [String]

  public init() {
    var list: UnsafeMutablePointer<statfs>?
    let count = getmntinfo_r_np(&list, MNT_NOWAIT)
    defer { free(list) }
    servers = UnsafeBufferPointer(start: list, count: Int(max(count, 0))).filter { $0.f_flags & UInt32(MNT_LOCAL) == 0 }.map { mount in
      withUnsafeBytes(of: mount.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    // the system's own, which only stands for folders
    }.filter { $0 != "/" && !$0.hasPrefix("/System/") }
  }

  public func key(_ folder: String) -> String { of(Self.clean(folder)).key }

  /// a file's: of what its folder is, and its name, also if it is not there
  public func key(ofFile path: String) -> String {
    let path = Self.clean(path)
    return Self.join(of((path as NSString).deletingLastPathComponent), (path as NSString).lastPathComponent).key
  }

  /// of two keys: a folder is within itself. whole names count, /a/b is not in /a/bc
  public static func isWithin(_ key: String, _ folder: String) -> Bool {
    key == folder || key.hasPrefix(folder == "/" ? "/" : folder + "/")
  }

  private static func clean(_ path: String) -> String { "/" + path.split(separator: "/").joined(separator: "/") }
  private static func spelled(_ name: String, isCased: Bool) -> String {
    let name = name.precomposedStringWithCanonicalMapping
    return isCased ? name : name.lowercased()
  }
  private static func join(_ parent: Known, _ name: String) -> Known {
    Known(key: (parent.key == "/" ? "" : parent.key) + "/" + spelled(name, isCased: parent.isCased), isCased: parent.isCased)
  }

  private func of(_ path: String) -> Known {
    if let known = known[path] { return known }
    let found: Known
    if servers.contains(where: { Self.isWithin(path, $0) }) {
      found = Known(key: Self.spelled(path, isCased: false), isCased: false)
    } else if let real = PhotoFiles.realPath(path) {
      let isCased = pathconf(real, _PC_CASE_SENSITIVE) == 1
      found = Known(key: Self.spelled(real, isCased: isCased), isCased: isCased)
    } else if path == "/" {
      found = Known(key: "/", isCased: false)
    } else {
      // what is there of its way
      found = Self.join(of((path as NSString).deletingLastPathComponent), (path as NSString).lastPathComponent)
    }
    known[path] = found
    return found
  }
}
