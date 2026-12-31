import Foundation

/// a file that a missing photo had until an undo. it may be the photo's or
/// another's, and only the user can say: no look adds it, or gives it back
struct LetGo: Codable, Equatable, Sendable {
  /// where the photo is missing
  let from: String
  /// where the file is
  var to: String
  /// as it was there last. nil: its disk was away
  var file: FileID?
  /// PhotoLibrary.captureTime(of:)
  var taken: String?
  /// the user chose it, though it may be another picture
  let isOther: Bool

  init(_ one: RelocatedPhoto, isOther: Bool) {
    (from, to, file, taken, self.isOther) = (one.from, one.to, FileID(one.to), PhotoLibrary.captureTime(of: one.to), isOther)
  }

  /// also after a program changed it, but not if another has its place
  func isIt(_ now: FileID, _ photo: Int, _ isFile: (String, Int) -> Bool) -> Bool {
    if file == now { return true }
    let time = PhotoLibrary.captureTime(of: to)
    return file == nil ? isOther || time == nil || isFile(to, photo) : time == taken
  }
}

extension SavedFolders {
  /// what was let go of and is still for the user to say: the photo is in the
  /// library and has no file, and the file is not in it. it goes along with
  /// files the look found elsewhere
  /// - known: the keys of the library's files
  func letGo(_ look: FolderLook, _ photos: [PhotoFile], known: Set<String>, keys: FolderKeys, isFile: (String, Int) -> Bool) -> [LetGo] {
    guard !change({ $0.letGo.isEmpty }) else { return [] }
    let missing = Dictionary(photos.map { ($0.path, $0.photo) }, uniquingKeysWith: min)
    let files = Dictionary(look.files.map { ($0.key, $0) }) { a, _ in a }
    return change { content in
      content.letGo = content.letGo.compactMap { one in
        guard let photo = missing[one.from], FileID(one.from) == nil else { return nil }
        var one = one
        if let there = files[keys.key(ofFile: one.to)] {
          // to read it would download it
          guard !there.isAway else { return one }
          guard one.isIt(there.file, photo, isFile) else { return nil }
          if one.file != there.file { (one.file, one.taken) = (there.file, PhotoLibrary.captureTime(of: one.to)) }
        } else if let file = one.file, MissingPhotos.isCertainlyGone(one.to) {
          let same = look.files.filter { $0.file == file && !$0.isAway && !known.contains($0.key) }
          let name = (one.to as NSString).lastPathComponent
          if let moved = same.first(where: { ($0.path as NSString).lastPathComponent == name }) ?? same.first(where: { isFile($0.path, photo) }) {
            one.to = moved.path
            content.apart.insert(MissingPhotos.pair(one.from, one.to))
          }
        }
        return known.contains(keys.key(ofFile: one.to)) ? nil : one
      }
      return content.letGo
    }
  }
}
