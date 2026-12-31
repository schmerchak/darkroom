import Darwin
import Foundation

/// a missing photo with files that may be its: several copies, or one that an
/// undo took from it. only the user can say
public struct UnclearPhoto: Equatable, Sendable {
  let photo: Int
  /// where it is missing
  let from: String
  var files: [String]

  /// the folder a file is in, or the one above that was moved or copied whole:
  /// below it all is as it was
  static func place(of file: String, from: String) -> String {
    var here = file.split(separator: "/").dropLast(), there = from.split(separator: "/").dropLast()
    while here != there, let name = here.last, here.count > 1, name == there.last {
      here.removeLast()
      there.removeLast()
    }
    return "/" + here.joined(separator: "/")
  }
}

extension [UnclearPhoto] {
  /// the folder that has files of most of them goes first, then the one with the
  /// newest file, by when it came there
  var places: [String] {
    var all: [String: (count: Int, newest: Double)] = [:]
    for one in self {
      for (place, files) in Dictionary(grouping: one.files, by: { UnclearPhoto.place(of: $0, from: one.from) }) {
        let newest = files.map { file -> Double in
          var there = stat()
          return lstat(file, &there) == 0 ? Double(there.st_ctimespec.tv_sec) + Double(there.st_ctimespec.tv_nsec) / 1e9 : 0
        }.max() ?? 0
        let was = all[place] ?? (0, 0)
        all[place] = (was.count + 1, Swift.max(was.newest, newest))
      }
    }
    return all.sorted { ($1.value.count, $1.value.newest, $0.key) < ($0.value.count, $0.value.newest, $1.key) }.map(\.key)
  }

  /// a file for each that has one, by its place. no two get the same as long as
  /// there are others: they would become one photo
  func chosen() -> [(one: UnclearPhoto, file: String)] {
    let places = places
    var used: Set<String> = []
    return compactMap { one in
      let files = one.files.map { (file: $0, place: places.firstIndex(of: UnclearPhoto.place(of: $0, from: one.from)) ?? 0) }
        .sorted { ($0.place, $0.file) < ($1.place, $1.file) }.map(\.file)
      guard let file = files.first(where: { !used.contains($0) }) ?? files.first else { return nil }
      used.insert(file)
      return (one, file)
    }
  }
}

/// what the user is asked about them, in one message for all
public struct UnclearQuestion: Equatable, Sendable {
  public let text: String
  public let details: [String]
  /// the buttons
  public let use: String, add: String

  /// from a worker: it asks the disk for the files' dates
  /// - isAgain: by an undo, just now
  init(_ photos: [UnclearPhoto], isAgain: Bool) {
    let missing = isAgain ? "missing again" : "missing", several = photos.count { $0.files.count > 1 }
    let places = photos.places, names = places.map { "“\($0 == "/" ? $0 : ($0 as NSString).lastPathComponent)”" }
    let others = places.count - 1
    let isOne = photos.count == 1
    let folders = others < 1 ? names.first ?? "" : others == 1 && names[0] != names[1] ? "\(names[0]) \(isOne ? "or" : "and") \(names[1])"
      : "\(names[0]) \(isOne ? "or" : "and") \(others.formatted()) other folder\(others == 1 ? "" : "s")"
    if let one = photos.first, isOne {
      let name = (one.from as NSString).lastPathComponent, file = ((one.files.first ?? "") as NSString).lastPathComponent
      text = "“\(name)” is \(missing). Its file seems to be \(several == 0 && file.lowercased() != name.lowercased() ? "“\(file)” " : "")in \(folders)."
      (use, add) = ("Use This File", several == 0 ? "Add as New Photo" : "Add as New Photos")
      details = several == 0 ? [] : ["There are \(one.files.count.formatted()) copies. “\(use)” takes the newest."]
    } else {
      text = "\(photos.count.photos) are \(missing). Their files seem to be in \(folders)."
      (use, add) = ("Use These Files", "Add as New Photos")
      let which = several == photos.count ? "Each has" : several == 1 ? "1 of them has" : "\(several.formatted()) of them have"
      details = several == 0 ? [] : ["\(which) more than one copy. “\(use)” takes those in the folder with most of the photos, or else the newest."]
    }
  }
}
