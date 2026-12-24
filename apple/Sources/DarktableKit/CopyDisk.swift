import Darwin
import Foundation

/// what the disk answered, as errno has it
public struct DiskError: Error, Equatable, Sendable {
  public let code: Int32
  public init(_ code: Int32) { self.code = code }
  static var last: DiskError { DiskError(errno) }
  var isFull: Bool { code == ENOSPC || code == EDQUOT }
  /// the device went, while the folder it was at may stay for a moment
  var isGone: Bool { code == ENXIO || code == ENODEV }
  /// it has no such call, as a network share may not: nothing went wrong
  var isUnsupported: Bool { [ENOTSUP, EOPNOTSUPP, EINVAL, ENOTTY, ENOSYS].contains(code) }
}

public struct FileFacts: Equatable, Sendable {
  public var size: Int64
  /// the disk it is on, and which file there: a drive that is pulled out can
  /// leave an empty folder of its name on the Mac's
  public var volume: Int
  public var file: UInt64
  public var isFile: Bool

  public init(size: Int64, volume: Int, file: UInt64, isFile: Bool) {
    (self.size, self.volume, self.file, self.isFile) = (size, volume, file, isFile)
  }
}

public protocol DiskReader: AnyObject {
  /// 0 at the end
  func read(into buffer: UnsafeMutableRawBufferPointer) throws(DiskError) -> Int
  func close()
}

public protocol DiskWriter: AnyObject {
  func write(_ bytes: UnsafeRawBufferPointer) throws(DiskError)
  /// what was written is on the disk itself, and not in a cache on the way
  func finish(modified: Date) throws(DiskError)
  func close()
}

/// all that copying does to disks: tests put one between that fails. there is
/// no way to write to or remove a file that has a name of its own
public protocol CopyDisk: Sendable {
  /// nil for nothing there
  func facts(_ path: String) throws(DiskError) -> FileFacts?
  func names(in folder: String) throws(DiskError) -> [String]
  func makeFolder(_ path: String) throws(DiskError)
  /// past the caches, where the disk can do that
  func open(_ path: String) throws(DiskError) -> any DiskReader
  /// a new file
  func create(_ temporary: TemporaryFile) throws(DiskError) -> any DiskWriter
  /// gives it its name, unless a file has that already
  func name(_ temporary: TemporaryFile, _ path: String) throws(DiskError)
  func remove(_ temporary: TemporaryFile)
  /// the names in a folder are on the disk
  func flush(_ folder: String) throws(DiskError)
  /// everything written to a folder's disk is
  func flushAll(_ folder: String) throws(DiskError)
}

/// a copy that is not checked yet. hidden and without a photo's ending, so
/// that nothing takes one for a photo
public struct TemporaryFile: Hashable, Sendable {
  public let folder: String
  public let name: String
  public var path: String { folder + "/" + name }

  init(in folder: String) {
    self.folder = folder
    name = ".darkroom-copy-\(getpid())-\(UUID().uuidString).partial"
  }

  /// one that a crash left; nil for any other name, and for one another
  /// running copy of the app may be writing
  init?(left name: String, in folder: String) {
    guard let match = name.wholeMatch(of: /\.darkroom-copy-([0-9]{1,9})-[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}\.partial/),
          let process = pid_t(match.1) else { return nil }
    guard process == getpid() || kill(process, 0) != 0 && errno == ESRCH else { return nil }
    (self.folder, self.name) = (folder, name)
  }
}

public struct MacDisk: CopyDisk {
  public init() {}

  public func facts(_ path: String) throws(DiskError) -> FileFacts? {
    var there = stat()
    guard lstat(path, &there) == 0 else {
      if errno == ENOENT || errno == ENOTDIR { return nil }
      throw .last
    }
    return FileFacts(size: Int64(there.st_size), volume: Int(there.st_dev), file: UInt64(there.st_ino),
                     isFile: there.st_mode & S_IFMT == S_IFREG)
  }

  public func names(in folder: String) throws(DiskError) -> [String] {
    guard let directory = opendir(folder) else { throw .last }
    defer { closedir(directory) }
    var names: [String] = []
    while let entry = readdir(directory) {
      names.append(withUnsafePointer(to: &entry.pointee.d_name) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
      })
    }
    return names
  }

  public func makeFolder(_ path: String) throws(DiskError) {
    guard mkdir(path, 0o755) != 0, errno != EEXIST else { return }
    throw .last
  }

  public func open(_ path: String) throws(DiskError) -> any DiskReader {
    let file = Darwin.open(path, O_RDONLY | O_CLOEXEC)
    guard file >= 0 else { throw .last }
    _ = fcntl(file, F_NOCACHE, 1)
    return Handle(file)
  }

  public func create(_ temporary: TemporaryFile) throws(DiskError) -> any DiskWriter {
    let file = Darwin.open(temporary.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
    guard file >= 0 else { throw .last }
    _ = fcntl(file, F_NOCACHE, 1)
    return Handle(file)
  }

  public func name(_ temporary: TemporaryFile, _ path: String) throws(DiskError) {
    if renamex_np(temporary.path, path, UInt32(RENAME_EXCL)) == 0 { return }
    guard errno == ENOTSUP || errno == EINVAL else { throw .last }
    // exFAT and FAT cannot do it in one step
    guard try facts(path) == nil else { throw DiskError(EEXIST) }
    guard rename(temporary.path, path) == 0 else { throw .last }
  }

  public func remove(_ temporary: TemporaryFile) { unlink(temporary.path) }

  public func flush(_ folder: String) throws(DiskError) {
    let file = Darwin.open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard file >= 0 else { throw .last }
    defer { Darwin.close(file) }
    if fcntl(file, F_FULLFSYNC) != 0 { try flushAll(folder) }
  }

  public func flushAll(_ folder: String) throws(DiskError) {
    guard sync_volume_np(folder, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT) == 0 else { throw .last }
  }

  /// reads and writes are calls, never a mapped file: a disk that is pulled
  /// out then answers with an error, and does not end the app
  private final class Handle: DiskReader, DiskWriter {
    private var file: Int32
    init(_ file: Int32) { self.file = file }
    deinit { close() }

    func read(into buffer: UnsafeMutableRawBufferPointer) throws(DiskError) -> Int {
      while true {
        let count = Darwin.read(file, buffer.baseAddress, buffer.count)
        if count >= 0 { return count }
        if errno != EINTR { throw .last }
      }
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws(DiskError) {
      var rest = bytes
      while !rest.isEmpty {
        let count = Darwin.write(file, rest.baseAddress, rest.count)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { throw count == 0 ? DiskError(EIO) : .last }
        rest = UnsafeRawBufferPointer(rebasing: rest[count...])
      }
    }

    func finish(modified: Date) throws(DiskError) {
      let seconds = modified.timeIntervalSince1970.rounded(.down)
      let time = timespec(tv_sec: Int(seconds), tv_nsec: Int((modified.timeIntervalSince1970 - seconds) * 1e9))
      // some disks keep no such dates: the copy is good without
      _ = withUnsafePointer(to: (time, time)) {
        $0.withMemoryRebound(to: timespec.self, capacity: 2) { futimens(file, $0) }
      }
      if fcntl(file, F_FULLFSYNC) != 0, fsync(file) != 0 { throw .last }
      // what the system still has of it is dropped, so that reading it back
      // asks the disk
      let size = Int(lseek(file, 0, SEEK_END))
      if size > 0, let map = mmap(nil, size, PROT_READ, MAP_SHARED, file, 0), map != MAP_FAILED {
        msync(map, size, MS_INVALIDATE)
        munmap(map, size)
      }
    }

    func close() {
      guard file >= 0 else { return }
      Darwin.close(file)
      file = -1
    }
  }
}
