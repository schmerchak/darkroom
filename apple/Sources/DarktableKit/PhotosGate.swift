import Foundation
import Photos
import Synchronization
import UniformTypeIdentifiers

/// a photo in the Photos app: what an import needs to know of it
public struct PhotosItem: Equatable, Sendable {
  public struct File: Equatable, Sendable {
    /// Photos keeps an edit's rendition beside what was shot, and a Live
    /// Photo's video beside its still
    public enum Role: Equatable, Sendable { case original, alternate, other }
    /// its place among the photo's files
    let index: Int
    let role: Role
    let name: String
    let isRaw: Bool

    init(index: Int, role: Role, name: String, isRaw: Bool) { (self.index, self.role, self.name, self.isRaw) = (index, role, name, isRaw) }
  }
  public struct Place: Equatable, Sendable {
    let latitude, longitude: Double
    init(latitude: Double, longitude: Double) { (self.latitude, self.longitude) = (latitude, longitude) }
  }
  public let id: String
  let files: [File]
  var date: Date?
  var place: Place?

  /// the file to copy: the raw, which can be either of the two, or else the
  /// picture as it was shot
  var original: File? {
    let shot = files.filter { $0.role != .other }
    return shot.first(where: \.isRaw) ?? shot.first { $0.role == .original } ?? shot.first
  }
}

/// why Photos did not do what it was asked, as a sentence
struct PhotosProblem: Error, Equatable { let reason: String }

/// all that the app does with the Photos library: it reads what was chosen,
/// and adds new photos. there is no way to change or remove what is there, and
/// PhotosGateTests sees that none comes in elsewhere
public protocol PhotosGate: Sendable {
  /// brings up the system's question the first time
  func mayRead() async -> Bool
  func mayAdd() async -> Bool
  /// nil: it is not there, or the app is not to see it. from a worker
  func item(_ id: String) -> PhotosItem?
  /// a new file at `url`, downloaded if it is only in iCloud. it ends early
  /// when its task is canceled
  func write(_ file: PhotosItem.File, of item: PhotosItem, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws
  /// a copy of a file as a new photo. from a worker
  func add(_ file: URL) throws
  /// what a test chooses, which has no picker. nil: the user is asked
  var chosen: [String]? { get }
}

public enum Photos {
  /// the user's library, but in a test run, whatever its script knows of this
  public static func of(_ environment: [String: String], home: String) -> any PhotosGate {
    TestHome.isTest(environment) ? FolderPhotos(root: URL(filePath: home).appending(path: FolderPhotos.folder)) : SystemPhotos()
  }
}

/// a test's: library/<photo>/<files>, where "edited…" is a rendition, and what
/// is added goes to added/. a file "refuses" there is the user who said no
struct FolderPhotos: PhotosGate {
  static let folder = "test-photos"
  let root: URL
  private var library: URL { root.appending(path: "library") }
  private func names(_ folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
  }

  func mayRead() async -> Bool { !FileManager.default.fileExists(atPath: root.appending(path: "refuses").path) }
  func mayAdd() async -> Bool { await mayRead() }
  var chosen: [String]? { names(library) }

  func item(_ id: String) -> PhotosItem? {
    let names = names(library.appending(path: id))
    guard !names.isEmpty else { return nil }
    return PhotosItem(id: id, files: names.enumerated().map { i, name in
      let type = UTType(filenameExtension: (name as NSString).pathExtension)
      return .init(index: i, role: name.hasPrefix("edited") || type?.conforms(to: .image) != true ? .other : .original,
                   name: name, isRaw: type?.conforms(to: .rawImage) == true)
    })
  }

  func write(_ file: PhotosItem.File, of item: PhotosItem, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
    try FileManager.default.copyItem(at: library.appending(path: item.id).appending(path: file.name), to: url)
  }

  func add(_ file: URL) throws {
    let to = root.appending(path: "added/\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: file, to: to.appending(path: file.lastPathComponent))
  }
}

struct SystemPhotos: PhotosGate {
  var chosen: [String]? { nil }

  /// macOS has no access that only reads: this one is needed for the files as
  /// they were shot, as the picker hands over an edited photo with its edits
  func mayRead() async -> Bool { await ask(.readWrite, "NSPhotoLibraryUsageDescription") }
  func mayAdd() async -> Bool { await ask(.addOnly, "NSPhotoLibraryAddUsageDescription") }

  private func ask(_ level: PHAccessLevel, _ text: String) async -> Bool {
    // without its text the system ends the app that asks
    guard Bundle.main.object(forInfoDictionaryKey: text) != nil else { return false }
    let answer = await PHPhotoLibrary.requestAuthorization(for: level)
    return answer == .authorized || answer == .limited
  }

  private func resources(_ id: String) -> (PHAsset, [PHAssetResource])? {
    PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject.map { ($0, PHAssetResource.assetResources(for: $0)) }
  }

  func item(_ id: String) -> PhotosItem? {
    guard let (asset, all) = resources(id) else { return nil }
    let files = all.enumerated().map { i, one in
      let type = one.contentType
      let role: PhotosItem.File.Role = switch one.type {
      case .photo: .original
      case .alternatePhoto: .alternate
      default: .other
      }
      return PhotosItem.File(index: i, role: role, name: Self.name(one.filename, type), isRaw: type.conforms(to: .rawImage))
    }
    return PhotosItem(id: id, files: files, date: asset.creationDate,
                      place: asset.location.map { .init(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) })
  }

  /// a file's name, which Photos need not know
  static func name(_ name: String?, _ type: UTType) -> String {
    let own = (name ?? "").replacing("/", with: "-")
    if !own.isEmpty, !own.hasPrefix("."), !(own as NSString).pathExtension.isEmpty { return own }
    return (own.isEmpty || own.hasPrefix(".") ? "Photo" : own) + (type.preferredFilenameExtension.map { "." + $0 } ?? "")
  }

  func write(_ file: PhotosItem.File, of item: PhotosItem, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
    guard let all = resources(item.id)?.1, all.indices.contains(file.index) else { throw PhotosProblem(reason: "It is no longer in Photos.") }
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
    let download = Download(try FileHandle(forWritingTo: url))
    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = true
    options.progressHandler = progress
    do {
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { done in
          guard download.begin(done) else { return }
          let request = PHAssetResourceManager.default().requestData(for: all[file.index], options: options) {
            download.take($0)
          } completionHandler: { download.end($0) }
          download.running(request)
        }
      } onCancel: { download.end(CancellationError()) }
    } catch let error as PHPhotosError { throw PhotosProblem(reason: Self.sentence(error)) }
  }

  func add(_ file: URL) throws {
    do {
      try PHPhotoLibrary.shared().performChangesAndWait {
        PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: file, options: nil)
      }
    } catch let error as PHPhotosError { throw PhotosProblem(reason: Self.sentence(error)) }
  }

  static func sentence(_ error: PHPhotosError) -> String {
    switch error.code {
    case .networkError, .networkAccessRequired: "It is only in iCloud, and couldn’t be downloaded. Check your internet connection."
    case .notEnoughSpace: "There isn’t enough room on the disk."
    case .invalidResource, .changeNotSupported: "Photos doesn’t take this kind of file."
    case .accessUserDenied, .accessRestricted: "Photos didn’t allow it."
    case .libraryVolumeOffline: "The disk with the Photos library isn’t connected."
    default: error.localizedDescription
    }
  }
}

/// one file on its way from Photos. it ends once, and nothing is written after
private final class Download: Sendable {
  private struct State {
    var file: FileHandle?
    var done: CheckedContinuation<Void, any Error>?
    var request: PHAssetResourceDataRequestID?
    /// canceled before it began
    var early: (any Error)?
  }
  private let state: Mutex<State>
  init(_ file: FileHandle) { state = Mutex(State(file: file)) }

  /// false: it was canceled
  func begin(_ done: CheckedContinuation<Void, any Error>) -> Bool {
    let early = state.withLock { s in
      if s.early == nil { s.done = done }
      return s.early
    }
    if let early { done.resume(throwing: early) }
    return early == nil
  }

  func running(_ request: PHAssetResourceDataRequestID) {
    let isOver = state.withLock { s in
      s.request = request
      return s.file == nil
    }
    if isOver { PHAssetResourceManager.default().cancelDataRequest(request) }
  }

  func take(_ data: Data) {
    let error = state.withLock { s -> (any Error)? in
      do { try s.file?.write(contentsOf: data) } catch { return error }
      return nil
    }
    if let error { end(error) }
  }

  func end(_ error: (any Error)?) {
    var error = error
    let (done, request) = state.withLock { s in
      do { try s.file?.close() } catch let closing { error = error ?? closing }
      s.file = nil
      if s.done == nil, s.early == nil { s.early = error }
      defer { s.done = nil }
      return (s.done, s.request)
    }
    guard let done else { return }
    if let error {
      if let request { PHAssetResourceManager.default().cancelDataRequest(request) }
      done.resume(throwing: error)
    } else { done.resume() }
  }
}
