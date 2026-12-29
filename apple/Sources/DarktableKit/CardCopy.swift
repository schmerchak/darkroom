import CryptoKit
import Darwin
import Foundation

/// what came of copying a card
public struct CardReport: Equatable, Sendable {
  /// why it ended before the last file
  public enum Stop: Equatable, Sendable { case canceled, cardGone, diskGone, diskFull }
  /// why the backup went no further
  public enum BackupTrouble: Equatable, Sendable { case gone, full, sameFolder }

  /// files, .xmp files too
  public internal(set) var files = 0
  public internal(set) var copied = 0
  /// the same file was there
  public internal(set) var skipped = 0
  public internal(set) var failures: [FileFailure] = []
  /// files the copy did not get to
  public internal(set) var left = 0
  public internal(set) var stop: Stop?
  /// the disk said that all of it is written
  public internal(set) var isOnDisk = false

  public internal(set) var hasBackup = false
  public internal(set) var backedUp = 0
  public internal(set) var backupSkipped = 0
  public internal(set) var backupFailures: [FileFailure] = []
  public internal(set) var backupTrouble: BackupTrouble?
  /// as `isOnDisk`, of the backup's
  public internal(set) var isBackupOnDisk = false
  /// its files, by path
  public internal(set) var backup: [String] = []

  /// photos in a folder of the file's date, as they have none of their own
  public internal(set) var undated = 0
  /// videos and such, which stay on the card
  public internal(set) var others = 0
  /// what became of the photos in the library
  public internal(set) var library = AddReport()

  /// every file is on the Mac, checked. what the backup has does not count
  public var isSafeToEject: Bool {
    stop == nil && left == 0 && failures.isEmpty && isOnDisk && copied + skipped == files
  }
  public var notBackedUp: Int { hasBackup ? files - backedUp - backupSkipped : 0 }
}

/// copies photos off a card. the card is only read. each file is written under
/// a temporary name, put on the disk, read back and compared with what was
/// read from the card, and only then gets its name; no file that is there is
/// written to or replaced
struct CardCopy {
  struct Progress: Equatable, Sendable {
    var files = 0, bytes: Int64 = 0
  }

  var disk: any CopyDisk = MacDisk()
  var isCanceled: () -> Bool = { false }
  var progress: (Progress) -> Void = { _ in }
  /// photos arrived, with their .xmp files: their paths on the Mac
  var arrived: ([String]) -> AddReport = { _ in AddReport() }

  private static let chunk = 4 << 20

  /// a folder that is copied to
  private final class Place {
    let root: String
    let volume: Int?
    /// nothing goes there any more
    var trouble: CardReport.BackupTrouble?
    /// looked through for what a crash left
    var swept: Set<String> = []
    /// which group has a name in this run, by folder and stem
    var taken: [String: Int] = [:]

    init(_ root: String, on disk: any CopyDisk) {
      self.root = root
      volume = (try? disk.facts(root))?.volume
      if volume == nil { trouble = .gone }
    }

    func path(_ folder: String) -> String { folder.isEmpty ? root : root + "/" + folder }
  }

  private enum Problem: Error {
    case canceled
    /// the card did not give a file, and why; or it is not there any more
    case card(String, isGone: Bool = false)
  }

  /// what a file is to be at a place, and what became of it
  private enum State: Equatable {
    case absent, same, copied
    case failed(String)
    var isThere: Bool { self == .same || self == .copied }
  }

  /// a file's bytes, told by their digest
  private typealias Digest = SHA256.Digest

  func run(_ groups: [CardGroup], by organize: CardOrganize, to folder: String, backup: String? = nil) -> CardReport {
    var report = CardReport()
    report.files = groups.reduce(0) { $0 + $1.files.count }
    report.hasBackup = backup != nil
    // as the library names them
    let mac = Place(PhotoFiles.realPath(folder) ?? folder, on: disk)
    let second = backup.map { Place(PhotoFiles.realPath($0) ?? $0, on: disk) }
    // the copy on the Mac is no backup of itself
    if let second, let a = try? disk.facts(mac.root), let b = try? disk.facts(second.root), a.volume == b.volume, a.file == b.file {
      second.trouble = .sameFolder
    }
    let cards = Dictionary(groups.map { ($0.card.root, (try? disk.facts($0.card.root))?.volume) }) { a, _ in a }
    func isGone(_ card: Card) -> Bool {
      guard let was = cards[card.root] ?? nil else { return true }
      return (try? disk.facts(card.root))?.volume != was
    }
    var done = Progress()

    for (i, group) in groups.enumerated() {
      if isCanceled() { report.stop = .canceled }
      if mac.trouble == nil, hasGone(mac) { mac.trouble = .gone }
      if mac.trouble != nil { report.stop = mac.trouble == .full ? .diskFull : .diskGone }
      guard report.stop == nil else {
        let rest = groups[i...]
        report.left += rest.reduce(0) { $0 + $1.files.count }
        break
      }
      let states = copy(group, i, folder: group.folder(organize), to: mac, and: second, isGone: { isGone(group.card) },
                        report: &report, done: &done)
      if !group.isDated { report.undated += zip(group.files, states).count { $0.kind != .sidecar && $1.isThere } }
    }

    if mac.trouble == nil, !hasGone(mac) { report.isOnDisk = (try? disk.flushAll(mac.root)) != nil }
    if let second {
      report.backupTrouble = second.trouble
      report.isBackupOnDisk = second.trouble == nil && !hasGone(second) && (try? disk.flushAll(second.root)) != nil
    }
    return report
  }

  private func hasGone(_ place: Place) -> Bool { (try? disk.facts(place.root))?.volume != place.volume }

  /// a group, to both places from one reading. what became of its files on
  /// the Mac
  private func copy(_ group: CardGroup, _ index: Int, folder: String, to mac: Place, and backup: Place?, isGone: () -> Bool,
                    report: inout CardReport, done: inout Progress) -> [State] {
    let places = [mac] + (backup.map { [$0] } ?? [])
    var digests: [Int: Digest] = [:]
    // files the card did not give
    var unread: [Int: DiskError] = [:]
    var states = places.map { _ in group.files.map { _ in State.absent } }
    var names = places.map { _ in 1 }
    var stop: CardReport.Stop?

    func card(_ i: Int) throws(Problem) -> Digest? {
      if let known = digests[i] { return known }
      if unread[i] != nil { return nil }
      do {
        let digest = try digest(group.files[i].path)
        digests[i] = digest
        return digest
      } catch let error as DiskError {
        unread[i] = error
        return nil
      } catch { throw .canceled }
    }

    do {
      for (p, place) in places.enumerated() where place.trouble == nil {
        (names[p], states[p]) = try find(group, index, folder: folder, in: place, from: p == 0 ? 1 : names[0], card: card)
      }
      for (i, file) in group.files.enumerated() {
        let before = done.bytes
        if isCanceled() { throw Problem.canceled }
        if let error = unread[i] {
          if error.isGone || isGone() { throw Problem.card(sentence(error), isGone: true) }
          for p in places.indices where states[p][i] == .absent { states[p][i] = .failed(sentence(error)) }
        }
        var wanted = places.indices.filter { states[$0][i] == .absent && places[$0].trouble == nil }
        if file.kind == .sidecar {
          // edits without their photo would be taken for another's
          for p in wanted where zip(group.files, states[p]).contains(where: { $0.kind != .sidecar && !$1.isThere }) {
            states[p][i] = .failed("Its photo couldn’t be copied.")
          }
          wanted.removeAll { states[$0][i] != .absent }
        }
        if !wanted.isEmpty {
          let targets = wanted.map { Target(place: places[$0], folder: places[$0].path(folder),
                                            path: places[$0].path(folder) + "/" + group.name(of: file, number: names[$0])) }
          var trouble: Problem?
          do throws(Problem) {
            try transfer(file, digests[i], to: targets) { progress(Progress(files: done.files, bytes: before + $0)) }
          } catch { trouble = error }
          for (p, target) in zip(wanted, targets) {
            if target.isNamed { states[p][i] = .copied } else if let problem = target.problem { states[p][i] = .failed(problem) }
          }
          if case .card(let reason, let wasGone) = trouble, !wasGone, !isGone() {
            for p in wanted where states[p][i] == .absent { states[p][i] = .failed(reason) }
          } else if let trouble {
            if case .card(let reason, _) = trouble { throw Problem.card(reason, isGone: true) }
            throw trouble
          }
          if mac.trouble != nil { break }
        }
        done.files += 1
        done.bytes = before + file.size
        progress(done)
      }
    } catch Problem.card { stop = .cardGone } catch { stop = .canceled }

    // the names too are on the disk before anything counts as copied
    for (p, place) in places.enumerated() where states[p].contains(.copied) {
      do throws(DiskError) {
        if hasGone(place) { throw DiskError(ENXIO) }
        try disk.flush(place.path(folder))
      } catch {
        // the end then says that the disk did not confirm it (flushAll)
        if error.isUnsupported { continue }
        if error.isGone || hasGone(place) { place.trouble = .gone }
        states[p] = states[p].map { $0 == .copied ? .failed(sentence(error)) : $0 }
      }
    }

    if mac.trouble != nil { stop = mac.trouble == .full ? .diskFull : .diskGone }
    report.stop = report.stop ?? stop
    for (file, state) in zip(group.files, states[0]) {
      switch state {
      case .copied: report.copied += 1
      case .same: report.skipped += 1
      case .failed(let reason): report.failures.append(FileFailure(path: file.path, reason: reason))
      case .absent: report.left += 1
      }
    }
    if backup != nil {
      for (file, state) in zip(group.files, states[1]) {
        switch state {
        case .copied: report.backedUp += 1
        case .same: report.backupSkipped += 1
        case .failed(let reason): report.backupFailures.append(FileFailure(path: file.path, reason: reason))
        case .absent: break
        }
        if state.isThere { report.backup.append(places[1].path(folder) + "/" + group.name(of: file, number: names[1])) }
      }
    }
    // its edits come with a photo: without them it waits for the next run
    let isWhole = !zip(group.files, states[0]).contains { $0.kind == .sidecar && $1 == .absent }
    if isWhole, mac.trouble == nil {
      let photos = zip(group.files, states[0]).filter { $0.kind != .sidecar && $1.isThere }
        .map { mac.path(folder) + "/" + group.name(of: $0.0, number: names[0]) }
      if !photos.isEmpty { report.library.merge(arrived(photos)) }
    }
    return states[0]
  }

  /// the first number at which none of the group's names is another file's,
  /// and which of its files are there
  private func find(_ group: CardGroup, _ index: Int, folder: String, in place: Place, from first: Int,
                    card: (Int) throws(Problem) -> Digest?) throws -> (Int, [State]) {
    let directory = place.path(folder)
    /// nil for another file of that name
    func state(_ i: Int, _ path: String) throws -> State? {
      let file = group.files[i], there: FileFacts?
      // what cannot be asked for is in the way
      do throws(DiskError) { there = try disk.facts(path) } catch { return nil }
      guard let there else { return .absent }
      guard there.isFile, there.size == file.size else { return nil }
      guard let wanted = try card(i) else { return .absent }
      do { return try digest(path) == wanted ? .same : nil } catch is DiskError { return nil }
    }
    number: for number in first..<10_000 {
      let key = (folder + "/" + (number == 1 ? group.stem : "\(group.stem)-\(number)")).lowercased()
      let paths = group.files.map { directory + "/" + group.name(of: $0, number: number) }
      var states: [State] = [], other: [Int] = []
      for (i, file) in group.files.enumerated() {
        let found = try state(i, paths[i])
        if found == nil, file.kind != .sidecar { continue number }
        if found == nil { other.append(i) }
        states.append(found ?? .failed("Another file of that name is there, perhaps with later edits. It stays."))
      }
      let isNew = zip(group.files, states).contains { $0.kind != .sidecar && $1 == .absent }
      if isNew {
        // another group's files of this run, or edits of a photo that is not
        // there any more
        guard other.isEmpty, place.taken[key] ?? index == index else { continue }
        let own = Set(paths.map { $0.lowercased() })
        for (i, file) in group.files.enumerated() where file.kind != .sidecar && states[i] == .absent {
          let edits = paths[i] + ".xmp"
          if !own.contains(edits.lowercased()), (try? disk.facts(edits)) != .some(nil) { continue number }
        }
      }
      place.taken[key] = index
      return (number, states)
    }
    return (first, group.files.map { _ in .failed("There are too many files of that name.") })
  }

  /// where one file goes
  private final class Target {
    let place: Place
    let folder: String
    let path: String
    let temporary: TemporaryFile
    var writer: (any DiskWriter)?
    var problem: String?
    /// the copy is good, and has its name
    var isNamed = false

    init(place: Place, folder: String, path: String) {
      (self.place, self.folder, self.path) = (place, folder, path)
      temporary = TemporaryFile(in: folder)
    }
  }

  private func fail(_ target: Target, _ error: DiskError) {
    target.writer?.close()
    target.writer = nil
    // of a drive that is gone, it may be in the folder left in its place
    disk.remove(target.temporary)
    if error.isGone || hasGone(target.place) { target.place.trouble = .gone } else if error.isFull { target.place.trouble = .full }
    target.problem = sentence(error)
  }

  /// one file, read once. a target's trouble is with it, and does not stop
  /// the others
  private func transfer(_ file: CardFile, _ known: Digest?, to targets: [Target], progress: (Int64) -> Void) throws(Problem) {
    // whatever ends this, no half file stays
    defer {
      for target in targets where target.problem == nil && !target.isNamed {
        target.writer?.close()
        disk.remove(target.temporary)
      }
    }
    let reader: any DiskReader
    do throws(DiskError) { reader = try disk.open(file.path) } catch { throw .card(sentence(error), isGone: error.isGone) }
    defer { reader.close() }
    for target in targets {
      do throws(DiskError) {
        try prepare(target)
        target.writer = try disk.create(target.temporary)
        // pulled out just now, its place may be a folder on the Mac's disk
        if hasGone(target.place) { throw DiskError(ENXIO) }
      } catch { fail(target, error) }
    }

    var hash = SHA256(), size: Int64 = 0
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.chunk, alignment: 16384)
    defer { buffer.deallocate() }
    while targets.contains(where: { $0.problem == nil }) {
      if isCanceled() { throw .canceled }
      let count: Int
      do throws(DiskError) { count = try reader.read(into: buffer) } catch { throw .card(sentence(error), isGone: error.isGone) }
      if count == 0 { break }
      let bytes = UnsafeRawBufferPointer(rebasing: buffer[..<count])
      hash.update(bufferPointer: bytes)
      size += Int64(count)
      for target in targets where target.problem == nil {
        do throws(DiskError) { try target.writer?.write(bytes) } catch { fail(target, error) }
      }
      progress(size)
    }
    guard targets.contains(where: { $0.problem == nil }) else { return }
    let digest = hash.finalize()
    guard size == file.size, known == nil || known == digest else { throw .card("The card gave different data each time it was read.") }

    for target in targets where target.problem == nil {
      do {
        try target.writer?.finish(modified: file.modified)
        target.writer?.close()
        target.writer = nil
        guard try self.digest(target.temporary.path) == digest else {
          disk.remove(target.temporary)
          target.problem = "What was written is not what was read from the card."
          continue
        }
        if hasGone(target.place) { throw DiskError(ENXIO) }
        try disk.name(target.temporary, target.path)
        target.isNamed = true
      } catch let error as DiskError { fail(target, error) } catch { throw .canceled }
    }
  }

  /// its folder is there, without what a crash left
  private func prepare(_ target: Target) throws(DiskError) {
    let place = target.place
    guard !hasGone(place) else { throw DiskError(ENXIO) }
    var path = place.root
    for part in target.folder.dropFirst(place.root.count).split(separator: "/") {
      path += "/" + part
      try disk.makeFolder(path)
    }
    guard place.swept.insert(target.folder).inserted, let names = try? disk.names(in: target.folder) else { return }
    for name in names { if let left = TemporaryFile(left: name, in: target.folder) { disk.remove(left) } }
  }

  private func digest(_ path: String) throws -> Digest {
    let reader = try disk.open(path)
    defer { reader.close() }
    var hash = SHA256()
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.chunk, alignment: 16384)
    defer { buffer.deallocate() }
    while true {
      if isCanceled() { throw Problem.canceled }
      let count = try reader.read(into: buffer)
      if count == 0 { return hash.finalize() }
      hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
    }
  }

  private func sentence(_ error: DiskError) -> String {
    switch error.code {
    case ENOSPC, EDQUOT: "The disk is full."
    case EACCES, EPERM: "You don’t have permission."
    case EROFS: "The disk can’t be written to."
    case ENXIO, ENODEV, ENOENT: "It is no longer there."
    case EEXIST: "Another file of that name appeared meanwhile."
    case EFBIG: "The file is too large for that disk."
    default: "The disk reported an error (\(String(cString: strerror(error.code))))."
    }
  }
}

/// whether the files fit
public struct CardRoom: Equatable, Sendable {
  public let needed: Int64
  public let free: Int64
  public var fits: Bool { needed <= free }

  /// what is there already, by name and size, needs none
  static func needed(for groups: [CardGroup], by organize: CardOrganize, in root: String, disk: any CopyDisk = MacDisk()) -> Int64 {
    // disks give out room in pieces, on a large card up to this much
    let piece: Int64 = 128 << 10
    return groups.reduce(0) { sum, group in
      let folder = group.folder(organize)
      return group.files.reduce(sum) { sum, file in
        let there = try? disk.facts([root, folder, file.name].filter { !$0.isEmpty }.joined(separator: "/"))
        return there?.size == file.size ? sum : sum + (file.size + piece - 1) / piece * piece
      }
    }
  }

  static func free(at path: String) -> Int64? {
    let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
    guard let values = try? URL(filePath: path).resourceValues(forKeys: keys) else { return nil }
    // the first counts what macOS can clear, and is 0 on disks without that
    return max(values.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values.volumeAvailableCapacity ?? 0))
  }
}
