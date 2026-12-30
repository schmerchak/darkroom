import Foundation
import Observation

/// gives missing photos the files the user finds for them, and those of the
/// same folder with them: on a worker, one after another, with undo
@MainActor @Observable
public final class PhotoLocating {
  public static let title = "Locate…"
  static let undoName = "Locate"

  /// a file the user chose that does not look like the photo's
  public struct Doubt: Equatable, Sendable {
    public let photo: Int
    public let file: String
    public let name: String, fileName: String
    /// by the cameras' clocks, as if they were in Greenwich
    public let taken: Date?, fileTaken: Date?
  }
  public struct Report: Equatable, Sendable {
    public let located: [RelocatedPhoto]
    /// those of the folder that are still missing
    public let missing: Int
    public let failure: String?
    /// the user chose a folder
    public let isFolder: Bool
  }

  public var isRunning: Bool { line.isRunning }
  @ObservationIgnored public weak var undoManager: UndoManager?
  /// a photo of this file may be open, and is to be left
  @ObservationIgnored public var prepare: ((_ files: [String]) async -> Void)?
  @ObservationIgnored public var onChange: ((_ photos: [RelocatedPhoto], _ isBack: Bool) async -> Void)?
  /// it takes longer than about a second
  @ObservationIgnored public var onWorking: (() -> Void)?
  @ObservationIgnored public var onFinished: ((Report) -> Void)?

  /// photos that got their files at once
  @MainActor @Observable public final class Step {
    var located: [RelocatedPhoto] = []
    /// the sidebar's rows that went along: as they were, and are
    var rows: [(was: SavedFolders.Place, now: SavedFolders.Place)] = []
    public internal(set) var isUndone = false
  }
  /// the undo manager does not keep them
  @ObservationIgnored private var steps: [Step] = []
  @ObservationIgnored private let line = SerialWork()
  @ObservationIgnored private let saved: SavedFolders
  private static let queue = DispatchQueue(label: "photo-locating", qos: .userInitiated)

  public init(_ saved: SavedFolders) { self.saved = saved }

  /// what speaks against a file the user chose; nil: it is the photo's
  public nonisolated static func doubt(_ photo: Int, _ url: URL) async -> Doubt? {
    await queue.run {
      guard !PhotoRelocation.isFile(url.path, of: photo) else { return nil }
      let old = PhotoLibrary.path(of: photo) ?? "", name = (old as NSString).lastPathComponent
      let taken = PhotoLibrary.recordedTime(of: photo), other = PhotoLibrary.captureTime(of: url.path)
      // neither is known to be another: a scan, say
      if other == nil, name.lowercased() == url.lastPathComponent.lowercased() { return nil }
      return Doubt(photo: photo, file: url.path, name: name, fileName: url.lastPathComponent, taken: taken, fileTaken: other.flatMap(PhotoLibrary.date))
    }
  }

  /// - isOther: the user was told of the doubt
  public func locate(_ photo: Int, at url: URL, isOther: Bool = false) {
    run {
      let one: RelocatedPhoto
      do throws(RemovalProblem) { one = try PhotoRelocation.locate(photo, at: url.path, isOther: isOther) } catch {
        return ([], 0, error.reason)
      }
      let from = (one.from as NSString).deletingLastPathComponent, to = (one.to as NSString).deletingLastPathComponent
      let (rest, missing) = Self.locateAll(from: from, to: to)
      return ([one] + rest, missing, nil)
    } files: { [url.path] }
  }

  /// a folder of the sidebar that was moved or renamed
  public func locate(folder: String, at url: URL) {
    run(isFolder: true) {
      let (all, missing) = Self.locateAll(from: folder, to: PhotoFiles.realPath(url.path) ?? url.path)
      return (all, missing, nil)
    } files: { [] }
  }

  private nonisolated static func locateAll(from: String, to: String) -> ([RelocatedPhoto], Int) {
    let library = MissingPhotos(photos: PhotoLibrary.files, isGone: { FileID($0) == nil }, isFile: { PhotoRelocation.isFile($0, of: $1) },
                                locate: { photo, path throws(RemovalProblem) in try PhotoRelocation.locate(photo, at: path) })
    func left() -> Int { Set(PhotoLibrary.files().map(\.path).filter { FolderKeys.isWithin($0, from) && FileID($0) == nil }).count }
    guard left() > 0 else { return ([], 0) }
    let matches = library.matches(among: PhotoFiles(in: [URL(filePath: to)]).paths, moved: (from, to))
    let all = matches.compactMap { match in autoreleasepool { try? library.locate(match.photo, match.file) } }
    return (all, left())
  }

  private func run(isFolder: Bool = false, _ work: @escaping @Sendable () -> ([RelocatedPhoto], Int, String?),
                   files: @escaping @Sendable () -> [String]) {
    let step = Step()
    line.add { [self] in
      let telling = Task {
        try await Task.sleep(for: .seconds(1))
        onWorking?()
      }
      await prepare?(files())
      let (located, missing, failure) = await Self.queue.run { [saved] in
        let done = work()
        saved.forget(done.0.map(\.to))
        saved.joinAgain(done.0)
        return done
      }
      step.located = located
      if !located.isEmpty {
        await follow(step)
        steps.append(step)
        register(step) { $0.undo(step) }
        await onChange?(located, false)
      }
      telling.cancel()
      onFinished?(Report(located: located, missing: missing, failure: failure, isFolder: isFolder))
    }
  }

  /// photos that were found without being asked for. it is no step of the
  /// window's undo, whose redo it would end: `undo` is for a button
  public func found(_ located: [RelocatedPhoto]) -> Step {
    let step = Step()
    step.located = located
    steps.append(step)
    line.add { [self] in
      await follow(step)
      await onChange?(located, false)
    }
    return step
  }

  private func follow(_ step: Step) async {
    let located = step.located
    step.rows = await Self.queue.run { [saved] in saved.follow(located) }
  }

  public func undo(_ step: Step) {
    guard !step.isUndone else { return }
    step.isUndone = true
    if undoManager?.isUndoing == true { register(step) { $0.redo(step) } }
    line.add { [self] in
      let (located, rows) = (step.located, step.rows)
      await prepare?(located.map(\.to))
      let failure = await Self.queue.run { [saved] () -> String? in
        var failure: String?
        // the last first: each finds the library as it left it
        for one in located.reversed() {
          do throws(RemovalProblem) { try PhotoRelocation.undo(one) } catch { failure = error.reason }
        }
        saved.keepApart(located)
        saved.putBack(rows)
        return failure
      }
      await onChange?(located, true)
      if let failure { onFinished?(Report(located: [], missing: 0, failure: failure, isFolder: false)) }
    }
  }

  private func redo(_ step: Step) {
    step.isUndone = false
    register(step) { $0.undo(step) }
    line.add { [self] in
      let was = step.located
      await prepare?(was.map(\.to))
      step.located = await Self.queue.run { [saved] in
        saved.joinAgain(was)
        return was.compactMap { try? PhotoRelocation.locate($0.photo, at: $0.to) }
      }
      await follow(step)
      await onChange?(step.located, false)
    }
  }

  private func register(_ step: Step, _ back: @escaping @MainActor (PhotoLocating) -> Void) {
    undoManager?.registerStep(Self.undoName, with: step) { [weak self] _ in if let self { back(self) } }
  }

  public func finished() async { await line.finished() }
}

extension PhotoLocating.Report {
  /// "“A.cr2” and 11 other photos were found. 3 are still missing."
  public var summary: String {
    if let failure { return failure }
    guard let first = located.first else { return "None of the missing photos were found there." }
    let name = "“\((first.to as NSString).lastPathComponent)”"
    let found = isFolder ? "\(located.count.photos) \(located.count == 1 ? "was" : "were") found."
      : located.count == 1 ? "\(name) was found."
      : "\(name) and \(located.count == 2 ? "1 other photo" : "\((located.count - 1).formatted()) other photos") were found."
    return missing == 0 ? found : "\(found) \(missing.formatted()) from the same folder \(missing == 1 ? "is" : "are") still missing."
  }
  public var isProblem: Bool { failure != nil || located.isEmpty }
}

extension SavedFolders {
  /// a row whose folder is gone and whose photos all are elsewhere goes along,
  /// if they lie there as they did. the photos have their files already
  func follow(_ located: [RelocatedPhoto]) -> [(was: Place, now: Place)] {
    let gone = change { $0.places }.filter { place in
      located.contains { FolderKeys.isWithin($0.from, place.path) } && MissingPhotos.isCertainlyGone(place.path)
    }
    guard !gone.isEmpty else { return [] }
    let left = PhotoLibrary.files().map(\.path), keys = FolderKeys()
    return gone.compactMap { place in
      guard !left.contains(where: { FolderKeys.isWithin($0, place.path) }) else { return nil }
      // some may have been moved within it too
      let to = Set(located.filter { FolderKeys.isWithin($0.from, place.path) }.compactMap { one -> String? in
        let below = String(one.from.dropFirst(place.path.count))
        return one.to.hasSuffix(below) ? String(one.to.dropLast(below.count)) : nil
      })
      guard to.count == 1, let path = to.first, !path.isEmpty else { return nil }
      let now = Place(path: path, isByHand: place.isByHand, unseen: place.unseen.map { path + $0.dropFirst(place.path.count) })
      change { content in
        content.places.removeAll { $0.path == place.path }
        if !content.places.contains(where: { keys.key($0.path) == keys.key(path) }) { content.places.append(now) }
      }
      return (place, now)
    }
  }

  func putBack(_ rows: [(was: Place, now: Place)]) {
    for (was, now) in rows {
      change { content in content.places.removeAll { $0 == now } }
      putBack(was)
    }
  }

  func keepApart(_ located: [RelocatedPhoto]) {
    change { content in for one in located { content.apart.insert(MissingPhotos.pair(one.from, one.to)) } }
  }
  func joinAgain(_ located: [RelocatedPhoto]) {
    change { content in for one in located { content.apart.remove(MissingPhotos.pair(one.from, one.to)) } }
  }
}
