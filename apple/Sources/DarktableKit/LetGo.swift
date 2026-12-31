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
  /// the user is told of them, once in a run of the app. those not told of before
  func tell(_ photos: [UnclearPhoto]) -> [UnclearPhoto] {
    told.withLock { told in photos.filter { told.insert($0.from).inserted } }
  }

  /// a file for each, as they are now: with those that were moved since, and
  /// without those that another file has the place of
  func choose(_ photos: [UnclearPhoto]) -> (chosen: [RelocatedPhoto], others: Set<Int>, failures: [FileFailure]) {
    let letGo = Dictionary(grouping: change { $0.letGo }, by: \.from)
    var failures: [FileFailure] = []
    let found = photos.map { one in
      let its = letGo[one.from] ?? []
      let files = its.filter { its in FileID(its.to).map { its.isIt($0, one.photo, PhotoRelocation.isFile) } == true }.map(\.to)
        + one.files.filter { file in !its.contains { $0.to == file } && PhotoRelocation.isFile(file, of: one.photo) }
      if files.isEmpty {
        let isThere = one.files.contains { FileID($0) != nil }
        failures.append(FileFailure(path: one.files.first ?? one.from, reason: isThere ? "The file is another one now." : "The file is no longer there."))
      }
      return UnclearPhoto(photo: one.photo, from: one.from, files: files)
    }
    let chosen = found.chosen()
    return (chosen.map { RelocatedPhoto(photo: $0.one.photo, now: $0.one.photo, gone: [], from: $0.one.from, to: $0.file, number: 0) },
            Set(chosen.filter { chosen in letGo[chosen.one.from]?.contains { $0.to == chosen.file && $0.isOther } == true }.map(\.one.photo)), failures)
  }

  /// the user says they are other photos: the files to add. until they are in the
  /// library no look takes them for the photos'
  func separate(_ photos: [UnclearPhoto]) -> [String] {
    let letGo = Dictionary(grouping: change { $0.letGo }, by: \.from)
    var files: [String] = [], new: [LetGo] = []
    for one in photos {
      let its = (letGo[one.from] ?? []).map(\.to), copies = one.files.filter { !its.contains($0) && FileID($0) != nil }
      new += copies.map { LetGo(RelocatedPhoto(photo: one.photo, now: one.photo, gone: [], from: one.from, to: $0, number: 0), isOther: false) }
      files += its.filter { FileID($0) != nil } + copies
    }
    if !new.isEmpty {
      change { content in
        content.letGo += new
        content.apart.formUnion(new.map { MissingPhotos.pair($0.from, $0.to) })
      }
    }
    var seen: Set<String> = []
    return files.filter { seen.insert($0).inserted }
  }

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
