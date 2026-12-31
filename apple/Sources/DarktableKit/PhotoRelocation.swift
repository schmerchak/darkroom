import CDTEngine
import Darwin
import Foundation

/// a photo whose file was found where it is now, and what it takes to undo that
/// while the app runs
public struct RelocatedPhoto: Equatable, Sendable {
  /// what was missing, and what has its edits now: another photo of the file
  /// may have had all it had
  public let photo: Int, now: Int
  /// photos of the library that are one with another now
  public let gone: [Int]
  /// where the file was, and is
  public let from: String, to: String
  let number: Int32
}

/// a missing photo's way to its file, one after another. it can wait for the
/// library and the disk: from a worker
enum PhotoRelocation {
  /// `isOther`: the user chose a file that may be another picture. `waits`: also
  /// for a photo that is open
  static func locate(_ photo: Int, at path: String, isOther: Bool = false, waits: Bool = true) throws(RemovalProblem) -> RelocatedPhoto {
    var done = dte_relocated()
    let from = PhotoLibrary.path(of: photo) ?? ""
    switch Int(dte_photo_relocate(Int32(photo), path, isOther ? 1 : 0, waits ? 1 : 0, &done)) {
    case DTE_OUT_DONE:
      defer { dte_free(done.gone) }
      return RelocatedPhoto(photo: photo, now: Int(done.image), gone: UnsafeBufferPointer(start: done.gone, count: Int(done.count)).map(Int.init),
                            from: from, to: PhotoFiles.realPath(path) ?? path, number: done.number)
    case DTE_OUT_GONE: throw RemovalProblem(reason: "It’s no longer in the library.")
    case DTE_OUT_KNOWN: throw RemovalProblem(reason: "Its file is where it was.")
    case DTE_OUT_MISSING where access(path, F_OK) != 0: throw RemovalProblem(reason: "The file is no longer there.")
    case DTE_OUT_MISSING where access(path, R_OK) != 0: throw RemovalProblem(reason: "You don’t have permission to read the file.")
    case DTE_OUT_MISSING: throw RemovalProblem(reason: "“\((path as NSString).lastPathComponent)” isn’t a photo file.")
    case DTE_OUT_BUSY: throw RemovalProblem(reason: "It’s still being saved or exported.")
    default: throw .library
    }
  }

  static func undo(_ relocated: RelocatedPhoto) throws(RemovalProblem) {
    switch Int(dte_photo_relocate_back(relocated.number)) {
    case DTE_OUT_DONE: return
    case DTE_OUT_GONE: throw RemovalProblem(reason: "It’s no longer in the library.")
    case DTE_OUT_KNOWN: throw RemovalProblem(reason: "Another photo was added where it was.")
    case DTE_OUT_BUSY: throw RemovalProblem(reason: "It’s still being saved or exported.")
    default: throw .library
    }
  }

  /// taken at the same time by the same camera
  static func isFile(_ path: String, of photo: Int) -> Bool { dte_is_file_of(Int32(photo), path) != 0 }
}
