import Foundation
import Synchronization

/// a folder in the sidebar: all photos of the library in it and below it
public struct SavedFolder: Identifiable, Equatable, Sendable {
  public let path: String
  /// how many photos the library has there
  public let count: Int
  /// the library's folders there, by id
  public let folders: Set<Int>

  public var id: String { path }
  public var name: String { path == "/" ? path : (path as NSString).lastPathComponent }
  public var source: PhotoSource { .folder(path) }

  public init(path: String, count: Int, folders: Set<Int>) { (self.path, self.count, self.folders) = (path, count, folders) }
}

/// the folders the user keeps in the sidebar, in a file beside the library,
/// which knows nothing of them. everything here waits for the disk: from a
/// worker
public final class SavedFolders: Sendable {
  public struct Place: Codable, Equatable, Sendable {
    public let path: String
    /// the user added it, and all that is in it. false: it is from before
    /// there was this list, when a folder was in the library for one photo of it
    var isByHand: Bool
    /// folders in it whose photos are not to be added if they are there as they
    /// are looked through first: the user has not asked for them
    var unseen: [String]
    /// the step of PhotoLocating that added it, until the user does too. only
    /// as long as there is undo: it is not in the file
    var addedBy: ObjectIdentifier?

    private enum CodingKeys: CodingKey { case path, isByHand, unseen }
  }

  struct Content: Codable, Equatable {
    var places: [Place] = []
    /// files that are not to be added, by path
    var notes: [String: FolderNote] = [:]
    var writing: [FolderWriting] = []
    /// what macOS let the app see, and whom (GuardedFolders)
    var allowed: [String: String] = [:]
    /// files that the user says are not a missing photo's (MissingPhotos.pair)
    var apart: Set<String> = []
    /// those of them the user has not said more of. not a kind of note: a
    /// version before this one could not read the file then
    var letGo: [LetGo] = []

    init(places: [Place]) { self.places = places }
    init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      places = try c.decode([Place].self, forKey: .places)
      // not in a file of the version before
      notes = try c.decodeIfPresent([String: FolderNote].self, forKey: .notes) ?? [:]
      writing = try c.decodeIfPresent([FolderWriting].self, forKey: .writing) ?? []
      allowed = try c.decodeIfPresent([String: String].self, forKey: .allowed) ?? [:]
      apart = try c.decodeIfPresent(Set<String>.self, forKey: .apart) ?? []
      letGo = try c.decodeIfPresent([LetGo].self, forKey: .letGo) ?? []
    }
  }

  private let content: Mutex<Content?>
  private let changes = Mutex(0)
  /// goes up with each change
  var revision: Int { changes.withLock { $0 } }
  /// the writings of this run
  let isWriting = Mutex<Set<UUID>>([])
  /// missing photos the user was told of in this run, by where they are missing
  let told = Mutex<Set<String>>([])
  let directory: URL
  private var file: URL { directory.appending(path: "folders.json") }

  /// nothing is read yet
  public init(in directory: URL) {
    self.directory = directory
    content = Mutex(nil)
  }

  /// what the file has. without one, or one that cannot be read, the list
  /// starts with what the library has, `folders`: the topmost of them
  private func read(_ content: inout Content?, from folders: () -> [LibraryFolder]) -> Content {
    if let content { return content }
    if FileManager.default.fileExists(atPath: file.path) {
      if let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Content.self, from: data) {
        content = kept
        return kept
      }
      // not written over: it may be a later version's
      try? FileManager.default.moveItem(at: file, to: file.deletingPathExtension().appendingPathExtension("\(Int(Date.now.timeIntervalSince1970)).json"))
    }
    let first = Content(places: Self.topmost(folders().map(\.path)).map { Place(path: $0, isByHand: false, unseen: [$0]) })
    content = first
    write(first)
    return first
  }

  private func write(_ content: Content) {
    // whole or not at all, also if the app is killed
    guard let data = try? JSONEncoder().encode(content) else { return }
    try? data.write(to: file, options: .atomic)
  }

  /// makes the first list, if there is none yet, before a photo is opened: its
  /// folder is not to be in it. the library has to be open
  public func begin() { content.withLock { _ = read(&$0, from: PhotoLibrary.readFolders) } }

  func change<T>(_ change: (inout Content) -> T) -> T {
    content.withLock { c in
      let was = read(&c, from: PhotoLibrary.readFolders)
      var now = was
      let result = change(&now)
      if now != was {
        c = now
        changes.withLock { $0 += 1 }
        write(now)
      }
      return result
    }
  }

  /// those that are in no other, each once
  static func topmost(_ paths: [String]) -> [String] {
    let keys = FolderKeys()
    var top: [(path: String, key: String)] = []
    for (path, key) in paths.map({ ($0, keys.key($0)) }).sorted(by: { ($0.1.count, $0.0) < ($1.1.count, $1.0) })
    where !top.contains(where: { FolderKeys.isWithin(key, $0.key) }) { top.append((path, key)) }
    return top.map(\.path).sorted()
  }

  /// the sidebar's rows, by name as the Finder sorts, of the folders the
  /// library has
  func rows(of folders: [LibraryFolder]) -> [SavedFolder] {
    let places = content.withLock { read(&$0, from: { folders }).places }, keys = FolderKeys()
    let known = folders.map { ($0, keys.key($0.path)) }
    return places.map { place in
      let key = keys.key(place.path), within = known.filter { FolderKeys.isWithin($0.1, key) }.map(\.0)
      return SavedFolder(path: place.path, count: within.reduce(0) { $0 + $1.count }, folders: Set(within.map(\.id)))
    }.sorted {
      switch $0.name.localizedStandardCompare($1.name) {
      case .orderedAscending: true
      case .orderedDescending: false
      case .orderedSame: $0.path < $1.path
      }
    }
  }

  /// the user adds these files and folders: each folder has a row from now on,
  /// and all that is in it is wanted. the same, a folder by its row's path
  /// - guarded: the user sees what macOS asks about them now
  public func take(_ urls: [URL], guarded: GuardedFolders = .current()) -> [URL] {
    let keys = FolderKeys()
    let taken = urls.map { url -> (url: URL, key: String, isFolder: Bool) in
      let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
      let real = PhotoFiles.realPath(url.path) ?? url.path
      let isLink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
      let there = isLink ? try? URL(filePath: real).resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) : values
      let isFolder = there?.isDirectory == true && there?.isPackage != true
      return (URL(filePath: isFolder ? real : url.path), isFolder ? keys.key(real) : keys.key(ofFile: real), isFolder)
    }
    let folders = taken.filter(\.isFolder), active = isWriting.withLock { $0 }
    return change { content in
      func isTaken(_ key: String) -> Bool { folders.contains { FolderKeys.isWithin(key, $0.key) } }
      if !folders.isEmpty {
        content.notes = content.notes.filter { !isTaken(keys.key(ofFile: $0.key)) }
        content.writing.removeAll { !active.contains($0.id) && isTaken(keys.key($0.folder)) }
      }
      for folder in folders { if let root = guarded.root(of: folder.url.path) { content.allowed[root] = guarded.identity } }
      return taken.map { url, key, isFolder in
        guard isFolder else { return url }
        for i in content.places.indices { content.places[i].unseen.removeAll { FolderKeys.isWithin(keys.key($0), key) } }
        if let i = content.places.firstIndex(where: { keys.key($0.path) == key }) {
          content.places[i].isByHand = true
          content.places[i].addedBy = nil
          return URL(filePath: content.places[i].path)
        }
        content.places.append(Place(path: url.path, isByHand: true, unseen: []))
        return url
      }
    }
  }

  /// adding these was stopped by the user: what is there now is not added later either
  public func leaveRest(of urls: [URL]) {
    let keys = FolderKeys(), these = Set(urls.map { keys.key($0.path) })
    change { content in
      for i in content.places.indices where these.contains(keys.key(content.places[i].path)) { content.places[i].unseen = [content.places[i].path] }
    }
  }

  /// the row goes, and nothing else. nil: there is none
  func remove(_ path: String) -> Place? {
    change { content in content.places.firstIndex { $0.path == path }.map { content.places.remove(at: $0) } }
  }

  /// as it was, unless there is a row for it again
  func putBack(_ place: Place) {
    let keys = FolderKeys(), key = keys.key(place.path)
    change { content in
      if !content.places.contains(where: { keys.key($0.path) == key }) { content.places.append(place) }
    }
  }
}

/// what the user does to the sidebar's folders, one after another on a worker,
/// with undo. the photos stay as they are
@MainActor public final class FolderRows {
  public nonisolated let saved: SavedFolders
  public weak var undoManager: UndoManager?
  /// the rows are others
  public var onChange: (() async -> Void)?

  private final class Step {
    let path: String
    var place: SavedFolders.Place?
    init(_ path: String) { self.path = path }
  }
  /// the undo manager does not keep them
  private var steps: [Step] = []
  private let line = SerialWork()
  private static let queue = DispatchQueue(label: "folder-rows", qos: .userInitiated)

  public init(_ saved: SavedFolders) { self.saved = saved }

  public static let removeTitle = "Remove from Sidebar"

  public func remove(_ path: String) {
    let step = Step(path)
    steps.append(step)
    remove(step)
  }

  private func remove(_ step: Step) {
    undoManager?.registerStep(Self.removeTitle, with: step) { [weak self] in self?.putBack($0) }
    line.add { [self] in
      step.place = await Self.queue.run { [saved, path = step.path] in saved.remove(path) }
      await onChange?()
    }
  }

  private func putBack(_ step: Step) {
    undoManager?.registerStep(Self.removeTitle, with: step) { [weak self] in self?.remove($0) }
    line.add { [self] in
      guard let place = step.place else { return }
      await Self.queue.run { [saved] in saved.putBack(place) }
      await onChange?()
    }
  }

  /// SavedFolders.take(), after what was asked for before
  public func take(_ urls: [URL]) async -> [URL] {
    var taken = urls
    line.add { [self] in taken = await Self.queue.run { [saved] in saved.take(urls) } }
    await line.finished()
    return taken
  }

  public func leaveRest(of urls: [URL]) { line.add { [saved] in await Self.queue.run { saved.leaveRest(of: urls) } } }

  public var isRunning: Bool { line.isRunning }
  public func finished() async { await line.finished() }
}
