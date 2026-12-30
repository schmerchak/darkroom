import CDTEngine
import Darwin
import Foundation

/// where a photo's files go: the Mac's Trash, but in tests, which have a folder
/// of their own and never touch the user's
public struct TrashCan: Sendable {
  /// moves a file there, and answers where it is now
  let put: @Sendable (URL) throws -> URL

  /// as the Finder: each disk has its own, and one without is an error. the
  /// file may get another name there
  static let system = TrashCan {
    var now: NSURL?
    try FileManager.default.trashItem(at: $0, resultingItemURL: &now)
    guard let now else { throw CocoaError(.fileWriteUnknown) }
    return now as URL
  }

  /// likewise with names that are taken
  static func folder(_ folder: URL) -> TrashCan {
    TrashCan { file in
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      var to = folder.appending(path: file.lastPathComponent), n = 1
      while FileID(to.path) != nil {
        n += 1
        to = folder.appending(path: "\(file.deletingPathExtension().lastPathComponent) \(n).\(file.pathExtension)")
      }
      try rename(file.path, to: to.path)
      return to
    }
  }

  /// in a test run's home
  static let testFolder = "test-trash"

  /// the Mac's, as the user starts the app. a test run gets a folder in its
  /// home, whatever its script knows of this
  public static func of(_ environment: [String: String], home: String) -> TrashCan {
    TestHome.isTest(environment) ? .folder(URL(filePath: home).appending(path: testFolder)) : .system
  }
}

/// tells a file from another that has its path. not by its number, which a
/// memory card's changes as it is moved, nor by its disk's, which can be
/// another once it was connected again
struct FileID: Codable, Equatable, Sendable {
  let size: Int64, seconds, nanoseconds: Int

  /// of a link itself. nil: there is nothing
  init?(_ path: String) {
    var s = stat()
    guard lstat(path, &s) == 0 else { return nil }
    self.init(s)
  }
  init(_ s: stat) {
    (size, seconds, nanoseconds) = (s.st_size, s.st_mtimespec.tv_sec, s.st_mtimespec.tv_nsec)
  }
}

/// never over another file
private func rename(_ from: String, to: String) throws {
  if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
  let code = errno
  // a disk that cannot promise it, or another disk
  guard code == ENOTSUP || code == EXDEV || code == EINVAL else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
  try FileManager.default.moveItem(atPath: from, toPath: to)
}

/// a photo's file that was taken out of the library, and what it takes to put
/// it back while the app runs
public struct RemovedPhoto: Equatable, Sendable {
  struct Moved: Equatable, Sendable {
    let from: String
    let to: String
    let file: FileID
  }
  /// the library's: all its versions
  public let photos: [Int]
  let path: String
  /// its sidecars, and it last. empty if only the library is without it
  let files: [Moved]
}

/// why something was left as it was, as a sentence
struct RemovalProblem: Error, Equatable {
  let reason: String
  /// only the library has its edits, and nothing else is in the way
  var losesEdits = false
}

/// a photo's way out of the library and back, one file after another. it can
/// wait for the library and the disk: from a worker
enum PhotoRemoval {
  /// out of the library with all its versions, and its files with their
  /// sidecars to `trash`; nil: they stay. nil for one that is not in the
  /// library any more: it went with another version of it. `anyway`: out of the
  /// library also if only that has its edits. one whose file was deleted already
  /// just leaves the library, either way: undo has its edits until the app ends
  static func takeOut(_ photo: Int, to trash: TrashCan?, anyway: Bool = false) throws(RemovalProblem) -> RemovedPhoto? {
    let path = PhotoLibrary.path(of: photo)
    let move = Moving(trash)
    var ids: UnsafeMutablePointer<Int32>?, count: Int32 = 0
    let result = dte_photo_take_out(Int32(photo), anyway ? 1 : 0, trash == nil ? nil : Moving.run, Unmanaged.passUnretained(move).toOpaque(), &ids, &count)
    defer { dte_free(ids) }
    switch Int(result) {
    case DTE_OUT_DONE:
      return RemovedPhoto(photos: UnsafeBufferPointer(start: ids, count: Int(count)).map(Int.init), path: path ?? "", files: move.moved)
    case DTE_OUT_GONE: return nil
    case DTE_OUT_MISSING where path.map { FileState(path: $0) } == .offline: throw .offline
    case DTE_OUT_MISSING, DTE_OUT_UNSAVED where !anyway && path.map { FileState(path: $0) } == .missing:
      return try takeOut(photo, to: nil, anyway: true)
    case DTE_OUT_MISSING: throw RemovalProblem(reason: "The file is no longer there.")
    case DTE_OUT_UNSAVED:
      let reason = switch path.map({ FileState(path: $0) }) {
      case .offline: "Its disk isn’t connected, and only the library has its latest edits. To keep them, connect the disk first."
      default: "Its edits couldn’t be saved beside it. To keep them, make sure you can write to its folder."
      }
      throw RemovalProblem(reason: reason, losesEdits: true)
    case DTE_OUT_SHARED: throw RemovalProblem(reason: "One of its sidecar files may belong to another photo.")
    case DTE_OUT_BUSY: throw RemovalProblem(reason: "It’s still being saved or exported.")
    case DTE_OUT_USED: throw RemovalProblem(reason: "Another photo uses it as an overlay.")
    default: throw move.problem ?? .library
    }
  }

  /// back to where it was, and what of it could not be: a file beside it that
  /// the library cannot write anew
  static func putBack(_ removed: RemovedPhoto) throws(RemovalProblem) -> FileFailure? {
    let move = Moving(back: removed.files)
    let ids = removed.photos.map(Int32.init)
    let result = dte_photo_put_back(ids, Int32(ids.count), removed.files.isEmpty ? nil : Moving.run, Unmanaged.passUnretained(move).toOpaque())
    switch Int(result) {
    case DTE_OUT_DONE: return move.lost
    case DTE_OUT_KNOWN: throw RemovalProblem(reason: "It’s in the library again already.")
    default: throw move.problem ?? .library
    }
  }
}

extension RemovalProblem {
  static let offline = RemovalProblem(reason: "Its disk isn’t connected.")
  static let library = RemovalProblem(reason: "The library could not be written.")

  init(_ error: any Error, moving path: String) {
    func has(_ code: Int, _ domain: String) -> Bool {
      var next: NSError? = error as NSError
      while let error = next {
        if error.domain == domain, error.code == code { return true }
        next = error.userInfo[NSUnderlyingErrorKey] as? NSError
      }
      return false
    }
    if FileState(path: path) == .offline {
      self = .offline
    } else if has(NSFeatureUnsupportedError, NSCocoaErrorDomain) {
      self.init(reason: "Its disk has no Trash.")
    } else if has(NSFileWriteNoPermissionError, NSCocoaErrorDomain) || has(Int(EACCES), NSPOSIXErrorDomain) || has(Int(EPERM), NSPOSIXErrorDomain) {
      self.init(reason: "You don’t have permission to move it.")
    } else if has(NSFileWriteVolumeReadOnlyError, NSCocoaErrorDomain) || has(Int(EROFS), NSPOSIXErrorDomain) {
      self.init(reason: "Its disk can’t be written.")
    } else if has(Int(EEXIST), NSPOSIXErrorDomain) || has(NSFileWriteFileExistsError, NSCocoaErrorDomain) {
      self = .taken
    } else {
      self.init(reason: error.localizedDescription)
    }
  }
  static let emptied = RemovalProblem(reason: "It’s no longer in the Trash.")
  static let taken = RemovalProblem(reason: "Another file is in its place.")
}

/// the files' part of it, which the engine calls (dte_move_files): all are
/// moved, or none
private final class Moving {
  private(set) var moved: [RemovedPhoto.Moved] = []
  private(set) var problem: RemovalProblem?
  private(set) var lost: FileFailure?
  private let trash: TrashCan?
  private let back: [RemovedPhoto.Moved]
  /// what the last go moved, to be taken back
  private var done: [(from: String, to: String)] = []
  /// the folders it made for that, the innermost last
  private var made: [String] = []

  init(_ trash: TrashCan?) { (self.trash, back) = (trash, []) }
  init(back: [RemovedPhoto.Moved]) { (trash, self.back) = (nil, back) }

  static let run: dte_move_files = { data, undo, paths, count in
    let this = Unmanaged<Moving>.fromOpaque(data!).takeUnretainedValue()
    if undo != 0 {
      this.takeBack()
      this.problem = this.problem ?? .library
      return 0
    }
    let paths = paths.map { list in (0..<Int(count)).map { String(cString: list[$0]!) } } ?? []
    do throws(RemovalProblem) {
      if let trash = this.trash { try this.out(paths, trash) } else { try this.bring() }
      return 0
    } catch {
      this.problem = error
      this.takeBack()
      return 1
    }
  }

  private func out(_ paths: [String], _ trash: TrashCan) throws(RemovalProblem) {
    for path in paths {
      guard let file = FileID(path) else { throw RemovalProblem(reason: "The file is no longer there.") }
      let to: String
      do { to = try trash.put(URL(filePath: path)).path } catch { throw RemovalProblem(error, moving: path) }
      done.append((path, to))
      moved.append(.init(from: path, to: to, file: file))
      // it says it did
      guard FileID(to) != nil, FileID(path) == nil else { throw RemovalProblem(reason: "It couldn’t be moved to the Trash.") }
    }
  }

  private func bring() throws(RemovalProblem) {
    guard let photo = back.last else { return }
    let folder = (photo.from as NSString).deletingLastPathComponent
    if FileState(path: folder) == .offline { throw .offline }
    var toMove: [RemovedPhoto.Moved] = [], gone: [String] = []
    for file in back {
      if let there = FileID(file.from) {
        // put back in the Finder already
        guard there == file.file else { throw .taken }
      } else if FileID(file.to) == file.file {
        toMove.append(file)
      } else if file == photo {
        throw .emptied
      } else {
        gone.append(file.from)
      }
    }
    if !toMove.isEmpty { try make(folder) }
    for file in toMove {
      do { try rename(file.to, to: file.from) } catch { throw RemovalProblem(error, moving: file.from) }
      done.append((file.to, file.from))
    }
    // the library writes a sidecar anew, but not another application's
    lost = gone.first { !$0.hasSuffix(".xmp") || $0.hasSuffix(".other.xmp") }.map { FileFailure(path: $0, reason: RemovalProblem.emptied.reason) }
  }

  /// a folder that was deleted meanwhile, with those it was in
  private func make(_ folder: String) throws(RemovalProblem) {
    var missing: [String] = [], path = folder
    while path != "/", !path.isEmpty, FileID(path) == nil {
      missing.insert(path, at: 0)
      path = (path as NSString).deletingLastPathComponent
    }
    for path in missing {
      do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false) } catch { throw RemovalProblem(error, moving: path) }
      made.append(path)
    }
  }

  private func takeBack() {
    for (from, to) in done.reversed() {
      do { try rename(to, to: from) } catch {
        // nothing is lost, but it is not where it was
        problem = RemovalProblem(reason: "“\((from as NSString).lastPathComponent)” couldn’t be moved back. It’s now at \(to).")
      }
    }
    // only if nothing else came into them
    for folder in made.reversed() { rmdir(folder) }
    (done, moved, made) = ([], [], [])
  }
}
