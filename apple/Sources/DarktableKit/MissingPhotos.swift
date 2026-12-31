import Darwin
import Foundation
import Synchronization

/// a photo of the library and where its file is to be
struct PhotoFile: Equatable, Sendable {
  let photo: Int
  let path: String
}

/// finds the files of photos that were moved outside the app
struct MissingPhotos: Sendable {
  struct Match: Equatable, Sendable {
    let photo: Int
    /// where it is missing
    let path: String
    let file: String
  }

  /// it is certainly not there: its disk is, and may be asked
  let isGone: @Sendable (String) -> Bool
  /// taken at the same time by the same camera
  let isFile: @Sendable (String, Int) -> Bool
  let locate: @Sendable (Int, String) throws(RemovalProblem) -> RelocatedPhoto

  static let none = MissingPhotos(isGone: { _ in false }, isFile: { _, _ in false },
                                  locate: { _, _ throws(RemovalProblem) in throw .library })

  /// the library's, for work nobody asked for: it waits for no photo that is
  /// open. it remembers what it read of files: the folders are looked through often
  static func library() -> MissingPhotos {
    let read = Read()
    return MissingPhotos(isGone: isCertainlyGone, isFile: read.isFile,
                         locate: { photo, path throws(RemovalProblem) in try PhotoRelocation.locate(photo, at: path, waits: false) })
  }

  private final class Read: Sendable {
    private let known = Mutex<[String: Bool]>([:])
    @Sendable func isFile(_ path: String, _ photo: Int) -> Bool {
      guard let file = FileID(path) else { return false }
      let key = "\(photo) \(file.size) \(file.seconds) \(file.nanoseconds) \(path)"
      if let was = known.withLock({ $0[key] }) { return was }
      let now = PhotoRelocation.isFile(path, of: photo)
      known.withLock { $0[key] = now }
      return now
    }
  }

  @Sendable static func isCertainlyGone(_ path: String) -> Bool {
    var there = stat()
    // a folder the app may not look into is none of these
    guard lstat(path, &there) != 0, errno == ENOENT || errno == ENOTDIR else { return false }
    return FileState(path: path) == .missing
  }

  /// what the user says does not belong together
  static func pair(_ old: String, _ new: String) -> String { old + "\n" + new }

  private static func name(_ path: String) -> String {
    (path as NSString).lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
  }

  /// those that are certain: a missing photo's name, and only one file that is it
  /// - photos: the library's
  /// - moved: a folder and where it is now. a file at its old place there needs
  ///   no date, and goes before others
  func matches(among files: [String], of photos: [PhotoFile], moved: (from: String, to: String)? = nil) -> [Match] {
    look(among: files, of: photos, moved: moved).matches
  }

  /// and those that only the user can tell: with several files that are it, or
  /// with one that was let go of. a file of the library is somebody's already
  /// - letGo: by where the photo is missing: those to tell of. a photo with none
  ///   of them there is in it too
  func look(among files: [String], of photos: [PhotoFile], apart: Set<String> = [], letGo: [String: [String]] = [:],
            moved: (from: String, to: String)? = nil, isKnown: (String) -> Bool = { _ in false }) -> (matches: [Match], unclear: [UnclearPhoto]) {
    let named = Dictionary(grouping: files, by: Self.name)
    var gone: [String: Int] = [:]
    // every version has the same file
    for photo in photos where named[Self.name(photo.path)] != nil || letGo[photo.path] != nil {
      if let moved, !FolderKeys.isWithin(photo.path, moved.from) { continue }
      gone[photo.path] = min(gone[photo.path] ?? .max, photo.photo)
    }
    var matches: [Match] = [], unclear: [UnclearPhoto] = []
    for (path, photo) in gone.sorted(by: { $0.key < $1.key }) {
      let others = (named[Self.name(path)] ?? []).filter { $0 != path && !apart.contains(Self.pair(path, $0)) }
      let isGone = !others.isEmpty && isGone(path)
      if isGone, let moved {
        let place = moved.to + path.dropFirst(moved.from.count)
        if others.contains(place), isFile(place, photo) || PhotoLibrary.captureTime(of: place) == nil {
          matches.append(Match(photo: photo, path: path, file: place))
          continue
        }
      }
      let its = isGone ? others.filter { isFile($0, photo) } : []
      if its.count == 1, letGo[path] == nil {
        matches.append(Match(photo: photo, path: path, file: its[0]))
      } else {
        let files = (letGo[path] ?? []) + its.filter { !isKnown($0) }
        if !files.isEmpty { unclear.append(UnclearPhoto(photo: photo, from: path, files: files)) }
      }
    }
    return (matches, unclear)
  }
}
