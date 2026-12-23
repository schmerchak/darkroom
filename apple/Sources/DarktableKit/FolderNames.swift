import Foundation

/// folders with the same name are told apart by the folder they are in, or
/// as many above it as it takes
public enum FolderNames {
  /// what to show beside a folder's name, by path; none for a name that is
  /// the only one
  public static func details(of paths: [String]) -> [String: String] {
    var details: [String: String] = [:]
    for same in Dictionary(grouping: Set(paths), by: { ($0 as NSString).lastPathComponent }).values where same.count > 1 {
      let above = same.map { path in (path, Array(path.split(separator: "/").dropLast())) }
      for (path, own) in above {
        let others = above.filter { $0.0 != path }.map(\.1)
        // the fewest that no other has in the same place
        let n = (1...max(own.count, 1)).first { n in !others.contains { $0.suffix(n) == own.suffix(n) } } ?? own.count
        details[path] = own.isEmpty ? "/" : own.suffix(n).joined(separator: "/")
      }
    }
    return details
  }
}
