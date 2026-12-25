import Foundation
import Observation

/// photos of a folder that is only looked at come into the library as
/// something is done with them, and then that is done. one after another, in
/// the order it was asked for
@MainActor @Observable
public final class PhotoAdmission {
  public struct Progress: Equatable, Sendable { public let done: Int, total: Int }
  /// once it takes a while
  public private(set) var progress: Progress?
  /// photos, by the ids they had, are in the library under these, with the
  /// marks a sidecar gave them: before what they were added for is done
  @ObservationIgnored public var onAdded: (([Int: Admitted]) -> Void)?
  /// those that could not be added, by name
  @ObservationIgnored public var onFailed: (([FileFailure]) -> Void)?

  public struct Admitted: Equatable, Sendable {
    public let photo: Int
    public let folder: Int
    public let marks: PhotoMarks
  }

  @ObservationIgnored private var last: Task<Void, Never>?
  @ObservationIgnored private var waiting = 0
  @ObservationIgnored private let files: BrowsedFiles
  @ObservationIgnored private let add: @Sendable (String) -> AddOutcome
  private static let queue = DispatchQueue(label: "photo-admission", qos: .userInitiated)

  public convenience init() { self.init(files: .shared) }

  init(files: BrowsedFiles, add: @escaping @Sendable (String) -> AddOutcome = PhotoLibrary.add) { (self.files, self.add) = (files, add) }

  public var isRunning: Bool { waiting > 0 }
  public func finished() async { while isRunning, let last { await last.value } }

  /// `then` gets the photos' ids in the library, without those that could not
  /// be added; at once if it has them all. `isWanted` is asked before the first
  /// is added
  public func callAsFunction(_ photos: [Int], isWanted: @escaping () -> Bool = { true }, then: @escaping ([Int]) -> Void) {
    guard photos.contains(where: { !LibraryPhoto.isInLibrary($0) }) else { return then(photos) }
    waiting += 1
    last = Task { [last] in
      await last?.value
      if isWanted() { await admit(photos, then) }
      waiting -= 1
    }
  }

  private func admit(_ photos: [Int], _ then: ([Int]) -> Void) async {
    var admitted: [Int: Admitted] = [:], failures: [FileFailure] = []
    let new = photos.filter { !LibraryPhoto.isInLibrary($0) }, began = ContinuousClock.now
    for (n, photo) in new.enumerated() {
      guard let path = files.path(of: photo) else { continue }
      if .now - began > .milliseconds(500) { progress = Progress(done: n, total: new.count) }
      let (outcome, marks) = await Self.queue.run { [add] in
        let outcome = autoreleasepool { add(path) }
        return switch outcome {
        case .added(let id, _), .known(let id, _): (outcome, PhotoMarks.read(image: id))
        case .failed: (outcome, nil)
        }
      }
      switch outcome {
      case .added(let id, let folder), .known(let id, let folder): admitted[photo] = Admitted(photo: id, folder: folder, marks: marks ?? PhotoMarks())
      case .failed(let reason): failures.append(FileFailure(path: path, reason: reason))
      }
    }
    if progress != nil { progress = nil }
    if !admitted.isEmpty { onAdded?(admitted) }
    let there = photos.compactMap { LibraryPhoto.isInLibrary($0) ? $0 : admitted[$0]?.photo }
    if !there.isEmpty { then(there) }
    if !failures.isEmpty { onFailed?(failures) }
  }
}
