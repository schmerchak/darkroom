import Foundation
import Security

/// a file in a listed folder that is not to be added by itself
struct FolderNote: Codable, Equatable, Sendable {
  enum Why: String, Codable {
    /// it was there before the folder was looked through first
    case older
    /// the user took the photo out of the library, and left its file or not
    case removed, trashed
    /// the app made it: an export, a card's backup
    case written
    case unreadable
  }
  let why: Why
  let file: FileID?

  /// another file can take the place of one that went to the Trash, and one that
  /// could not be read can be whole later
  func holds(for file: FileID) -> Bool { why == .unreadable || why == .trashed ? self.file == file : true }
}

/// the app writes photos into a folder that are not for the library. it is
/// noted before the first, for the files of a run that is killed
struct FolderWriting: Codable, Equatable, Sendable {
  let id: UUID
  let folder: String
  let began: Date
}

/// folders macOS asks the user about before an app sees what is in them
public struct GuardedFolders: Sendable {
  private let roots: [String]
  /// whom an answer is for: a build that is signed for this Mac only is another
  /// app to macOS each time
  let identity: String

  init(home: String, identity: String) {
    roots = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage"].map { (home + "/" + $0).lowercased() }
    self.identity = identity
  }

  /// the user's, also in a test run with a home of its own
  public static func current() -> GuardedFolders {
    let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
    return GuardedFolders(home: PhotoFiles.realPath(home) ?? home, identity: signer() ?? "")
  }

  private static func signer() -> String? {
    var code: SecCode?, file: SecStaticCode?, info: CFDictionary?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
          SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let info = info as? [CFString: Any] else { return nil }
    return info[kSecCodeInfoTeamIdentifier] as? String ?? (info[kSecCodeInfoUnique] as? Data)?.map { String(format: "%02x", $0) }.joined()
  }

  /// what macOS asks about for a folder, by its real path: all of a disk, or one
  /// of the home's. nil: nothing
  func root(of path: String) -> String? {
    let path = path.lowercased()
    if let root = roots.first(where: { FolderKeys.isWithin(path, $0) }) { return root }
    let parts = path.split(separator: "/", maxSplits: 3)
    return parts.count > 1 && parts[0] == "volumes" ? "/volumes/" + parts[1] : nil
  }
}

extension SavedFolders {
  /// they stay out, until they are added by hand
  public func leaveOut(_ paths: [String], trashed: Bool) {
    change { content in
      for path in paths { content.notes[path] = FolderNote(why: trashed ? .trashed : .removed, file: FileID(path)) }
    }
  }

  /// they are in the library again
  public func forget(_ paths: [String]) { change { content in for path in paths { content.notes[path] = nil } } }

  /// before files are written into a folder that are not to be added
  func startWriting(_ folder: String) -> UUID {
    let writing = FolderWriting(id: UUID(), folder: folder, began: .now)
    isWriting.withLock { _ = $0.insert(writing.id) }
    change { $0.writing.append(writing) }
    return writing.id
  }

  func finishWriting(_ id: UUID, _ files: [String]) {
    change { content in
      content.writing.removeAll { $0.id == id }
      for path in files where PhotoFiles.isPhotoName((path as NSString).lastPathComponent) {
        content.notes[path] = FolderNote(why: .written, file: FileID(path))
      }
    }
    isWriting.withLock { _ = $0.remove(id) }
  }

  func note(unreadable files: [FolderLook.File]) {
    guard !files.isEmpty else { return }
    change { content in for file in files { content.notes[file.path] = FolderNote(why: .unreadable, file: file.file) } }
  }

  /// the files of a look that are to be added. the others are noted, and which
  /// folders are still to be looked through first: at once, so that a look
  /// that is cut short is done over. `known`: the keys of the library's files,
  /// read after the look
  func judge(_ look: FolderLook, known: Set<String>, keys: FolderKeys, identity: String) -> [FolderLook.File] {
    let active = isWriting.withLock { $0 }
    return change { content in
      var notes: [String: (path: String, note: FolderNote)] = [:]
      // by name and file, to find those that were moved
      var byFile: [String: (path: String, note: FolderNote)] = [:]
      func name(_ path: String, _ file: FileID) -> String { "\(file.size) \(file.seconds) \(file.nanoseconds) \((path as NSString).lastPathComponent)" }
      for (path, note) in content.notes {
        notes[keys.key(ofFile: path)] = (path, note)
        if let file = note.file { byFile[name(path, file)] = (path, note) }
      }
      let ground = Ground(content, keys)
      let writing = content.writing.map { (writing: $0, key: keys.key($0.folder)) }
      var wanted: [FolderLook.File] = []
      for file in look.files {
        let noted = notes[file.key]
        if known.contains(file.key) {
          if let noted { content.notes[noted.path] = nil }
          continue
        }
        if let noted, noted.note.holds(for: file.file) { continue }
        if let moved = byFile[name(file.path, file.file)], moved.path != file.path, FileState(path: moved.path) == .missing {
          content.notes[moved.path] = nil
          content.notes[file.path] = moved.note
          continue
        }
        // a disk may keep whole seconds only
        if let made = writing.first(where: { FolderKeys.isWithin(file.key, $0.key) && file.changed > $0.writing.began.addingTimeInterval(-2) }) {
          // what is being written now is noted as it ends
          if !active.contains(made.writing.id) { content.notes[file.path] = FolderNote(why: .written, file: file.file) }
          continue
        }
        switch ground.of(file.key) {
        case .older: content.notes[file.path] = FolderNote(why: .older, file: file.file)
        case .wanted: if !file.isAway { wanted.append(file) }
        case .none: break
        }
      }
      let closed = look.closed.map { ($0, keys.key($0)) }
      for i in content.places.indices {
        content.places[i].unseen = content.places[i].unseen.flatMap { folder -> [String] in
          let key = keys.key(folder)
          return look.seen.contains(key) ? closed.filter { FolderKeys.isWithin($0.1, key) }.map(\.0) : [folder]
        }
      }
      let places = content.places.map { keys.key($0.path) }
      content.writing.removeAll { one in
        guard !active.contains(one.id) else { return false }
        let key = keys.key(one.folder)
        // in no listed folder, whoever adds it by hand wants what is in it
        return look.seen.contains(key) && !closed.contains { FolderKeys.isWithin($0.1, key) } || !places.contains { FolderKeys.isWithin(key, $0) }
      }
      for root in look.entered { content.allowed[root] = identity }
      for root in look.refused { content.allowed[root] = nil }
      return wanted
    }
  }

  /// those of the files that are still to be added: the user may have done
  /// something meanwhile
  func stillWanted(_ files: [FolderLook.File]) -> [FolderLook.File] {
    let content = change { $0 }, keys = FolderKeys(), ground = Ground(content, keys)
    var notes: [String: FolderNote] = [:]
    for (path, note) in content.notes { notes[keys.key(ofFile: path)] = note }
    let letGo = Set(content.letGo.map { keys.key(ofFile: $0.to) })
    return files.filter { file in
      let key = keys.key(ofFile: file.path)
      return !letGo.contains(key) && ground.of(key) == .wanted && notes[key]?.holds(for: file.file) != true
    }
  }

  /// what the listed folders say of a file in them: the innermost has its way
  private struct Ground {
    enum Answer { case none, older, wanted }
    private let places: [String], byHand: [String], unseen: [String]

    init(_ content: Content, _ keys: FolderKeys) {
      places = content.places.map { keys.key($0.path) }
      byHand = content.places.filter(\.isByHand).map { keys.key($0.path) }
      unseen = content.places.flatMap(\.unseen).map { keys.key($0) }
    }

    func of(_ key: String) -> Answer {
      guard places.contains(where: { FolderKeys.isWithin(key, $0) }) else { return .none }
      func inner(_ folders: [String]) -> Int { folders.filter { FolderKeys.isWithin(key, $0) }.map(\.count).max() ?? 0 }
      let older = inner(unseen)
      return older > 0 && older >= inner(byHand) ? .older : .wanted
    }
  }
}

/// an export whose files are not to come back as new photos
public final class NotedExport: ExportWork {
  private let job: any ExportWork
  private let saved: SavedFolders
  private let folder: String

  public init(_ job: any ExportWork, to folder: String, _ saved: SavedFolders) { (self.job, self.folder, self.saved) = (job, folder, saved) }

  public var count: Int { job.count }
  public var done: Int { job.done }
  public var at: Int? { job.at }
  public func cancel() { job.cancel() }

  public func run(each: (Int, ExportResult.Image) -> Void) -> ExportResult {
    let id = saved.startWriting(folder), result = job.run(each: each)
    saved.finishWriting(id, result.files)
    return result
  }
}
