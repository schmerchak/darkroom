import Foundation

/// the files of photos and folders for the Finder to show, looked for on a
/// worker: a disk may be slow to answer, and the library is asked where a photo is
@MainActor @Observable
public final class FinderFiles {
  public struct Found: Equatable, Sendable {
    public var files: [String] = []
    /// what is wrong with the first one that is not among them
    public var trouble: FileState?
  }

  /// one of the selected photos has a file; so it is taken to be until the disk
  /// has answered
  public private(set) var isThere = true
  /// what a test run would have shown: no window of the Finder comes up in one
  @ObservationIgnored public private(set) var shown: [String] = []

  /// each folder is a window of the Finder
  nonisolated static let folders = 10

  @ObservationIgnored private var asking: Task<Void, Never>?
  @ObservationIgnored private let path: @Sendable (Int) -> String?
  @ObservationIgnored private let opens: ([URL]) -> Void
  private static let isTest = TestHome.isTest(ProcessInfo.processInfo.environment)
  private static let queue = DispatchQueue(label: "finder-files", qos: .userInitiated)

  /// `open` shows these in the Finder
  public convenience init(open: @escaping ([URL]) -> Void) { self.init(path: { PhotoLibrary.path(of: $0) }, open: Self.isTest ? { _ in } : open) }

  init(path: @escaping @Sendable (Int) -> String?, open: @escaping ([URL]) -> Void) { (self.path, opens) = (path, open) }

  /// others are selected: `isThere` is asked for once the keys pause
  public func follow(_ selection: PhotoSelection) {
    if !isThere { isThere = true }
    ask(selection, after: .milliseconds(200))
  }

  /// again, for the same ones: a file may have gone, or be back
  public func ask(_ selection: PhotoSelection, after wait: Duration = .zero) {
    asking?.cancel()
    guard !selection.isEmpty else { return }
    asking = Task { [weak self, path] in
      try? await Task.sleep(for: wait)
      guard !Task.isCancelled else { return }
      var found = false
      for photo in [selection.current].compactMap(\.self) + selection.photos where !found {
        guard !Task.isCancelled else { return }
        found = await Self.queue.run { path(photo).map { FileState(path: $0) } == .present }
      }
      if let self, !Task.isCancelled, isThere != found { isThere = found }
    }
  }
  /// once `isThere` is known
  func asked() async { await asking?.value }

  /// those of the photos that are there, in no more than a few folders: the
  /// first ones'
  public func files(of photos: [Int]) async -> Found {
    await Self.queue.run { [path] in Self.find(photos.lazy.map { path($0) }) }
  }

  /// each photo's own that is there. of a file with several photos, only the
  /// first has it: it is to be copied once
  public func each(of photos: [Int]) async -> [Int: String] {
    await Self.queue.run { [path] in
      var found: [Int: String] = [:], known = Set<String>()
      for photo in photos {
        if let path = path(photo), !known.contains(path), FileState(path: path) == .present {
          known.insert(path)
          found[photo] = path
        }
      }
      return found
    }
  }

  private nonisolated static func find(_ paths: some Sequence<String?>) -> Found {
    var found = Found(), folders = Set<String>()
    for path in paths {
      let state = path.map { FileState(path: $0) } ?? .missing
      guard let path, state == .present else {
        found.trouble = found.trouble ?? state
        continue
      }
      let folder = (path as NSString).deletingLastPathComponent
      guard folders.contains(folder) || folders.count < Self.folders else { continue }
      folders.insert(folder)
      found.files.append(path)
    }
    return found
  }

  /// in the Finder's window of the folder they are in, selected there. what is
  /// wrong if none can be
  public func show(_ photos: [Int]) async -> FileState? { show(await files(of: photos)) }

  public func show(files: [String]) async -> FileState? { show(await Self.queue.run { Self.find(files) }) }

  public func show(folder: String) async -> FileState? { show(await Self.queue.run { Self.find([folder]) }) }

  private func show(_ found: Found) -> FileState? {
    guard !found.files.isEmpty else { return found.trouble ?? .missing }
    shown = found.files
    opens(found.files.map { URL(filePath: $0) })
    return nil
  }
}
