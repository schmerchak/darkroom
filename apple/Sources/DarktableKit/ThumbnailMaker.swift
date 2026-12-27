import CDTEngine
import CoreGraphics
import CoreVideo
import CryptoKit
import Foundation
import ImageIO
import IOSurface
import UniformTypeIdentifiers

/// a photo as a grid or a filmstrip shows it, or why it cannot
public struct Thumbnail: @unchecked Sendable {
  public enum State: Sendable, Equatable {
    case ready
    /// the file is gone, or its disk is not connected. the image is the last
    /// one made, if there is one
    case missing, offline
    /// the file cannot be read as a photo
    case damaged
  }
  /// decoded, in a color space of its own: sRGB for a camera's, Display P3
  /// for one with an edit
  public let image: CGImage?
  /// the image for a layer to show. a layer copies a CGImage, and converts its
  /// colors, on the main thread: 1 ms for each of 512 pixels. this one it
  /// takes as it is
  public let surface: IOSurface?
  public let state: State

  init(image: CGImage?, state: State = .ready) {
    let surface = image.flatMap(Self.surface)
    // one copy of the pixels in memory
    self.image = surface.flatMap(Self.image) ?? image
    self.surface = surface
    self.state = state
  }

  private static let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

  private static func surface(_ image: CGImage) -> IOSurface? {
    guard let space = image.colorSpace, space.model == .rgb, let named = space.copyPropertyList(),
          let surface = IOSurface(properties: [.width: image.width, .height: image.height, .bytesPerElement: 4,
                                               .pixelFormat: kCVPixelFormatType_32BGRA]) else { return nil }
    surface.lock(options: [], seed: nil)
    defer { surface.unlock(options: [], seed: nil) }
    guard let c = CGContext(data: surface.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                            bytesPerRow: surface.bytesPerRow, space: space, bitmapInfo: info) else { return nil }
    c.setBlendMode(.copy)
    c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    IOSurfaceSetValue(surface, kIOSurfaceColorSpace, named)
    return surface
  }

  private static func image(_ surface: IOSurface) -> CGImage? {
    guard let list = IOSurfaceCopyValue(surface, kIOSurfaceColorSpace), let space = CGColorSpace(propertyListPlist: list),
          let data = CGDataProvider(dataInfo: Unmanaged.passRetained(surface).toOpaque(), data: surface.baseAddress,
                                    size: surface.bytesPerRow * surface.height,
                                    releaseData: { info, _, _ in Unmanaged<IOSurface>.fromOpaque(info!).release() })
    else { return nil }
    return CGImage(width: surface.width, height: surface.height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: surface.bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: info),
                   provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
  }

  /// the longest side thumbnails are made at, in pixels
  static let sizes = [256, 512, 1024, 2048]
  /// the one for a side of `pixels`
  static func size(for pixels: Int) -> Int { sizes.first { $0 >= pixels } ?? sizes.last! }
}

/// makes thumbnails for a ThumbnailQueue, on its workers
protocol ThumbnailMaker: Sendable {
  /// from the disk or the camera's preview, several at a time. nil: it has
  /// to be rendered
  func quick(photo: Int, size: Int) -> Thumbnail?
  /// decoded and rendered with its edit, one at a time
  func render(photo: Int, size: Int) -> Thumbnail
}

/// what a photo's picture depends on
struct PhotoLook {
  let path: String
  let orientation: Orientation
  /// its embedded preview does not show it
  let isRendered: Bool
  /// names the path, edit and orientation
  let name: String

  init?(photo: Int) {
    var look = dte_look()
    guard dte_photo_look(Int32(photo), &look) != 0 else { return nil }
    defer { dte_look_free(&look) }
    path = String(cString: look.path)
    orientation = Orientation(rawValue: look.orientation)
    isRendered = look.render != 0
    name = shortHash("\(path)|\(look.edit.map { String(cString: $0) } ?? "")|\(look.orientation)")
  }

  /// a file's as it is
  init(path: String, orientation: Orientation) { (self.path, self.orientation, isRendered, name) = (path, orientation, false, "") }

  /// changes when the file is written again; nil without a file
  var file: String? {
    var s = stat()
    guard stat(path, &s) == 0 else { return nil }
    return shortHash("\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)|\(s.st_size)")
  }

  /// the picture in the file, encoded and not turned: the largest its camera
  /// left there, or the file, if that is a JPEG
  var embedded: Data? {
    if isJPEG { return try? Data(contentsOf: URL(filePath: path), options: .mappedIfSafe) }
    var count = 0
    guard let bytes = dte_embedded_preview(path, &count) else { return nil }
    return Data(bytesNoCopy: bytes, count: count, deallocator: .custom { p, _ in dte_free(p) })
  }
  var isJPEG: Bool { ["jpg", "jpeg"].contains((path as NSString).pathExtension.lowercased()) }
}

/// thumbnails of the library's photos. one without an edit shows the picture
/// its camera left in the file, as darktable's lighttable does by default
struct LibraryThumbnails: ThumbnailMaker {
  let store: ThumbnailStore

  func quick(photo: Int, size: Int) -> Thumbnail? {
    guard LibraryPhoto.isInLibrary(photo) else { return Self.browsed(photo, size: size) }
    guard let look = PhotoLook(photo: photo) else { return Thumbnail(image: nil, state: .missing) }
    guard let file = look.file else {
      let kept = store.load(photo: photo, size: size, look: look.name, file: nil)
      return Thumbnail(image: kept, state: FileState(path: look.path) == .offline ? .offline : .missing)
    }
    if let kept = store.load(photo: photo, size: size, look: look.name, file: file) { return Thumbnail(image: kept) }
    guard !look.isRendered, let image = Self.preview(look, size: size) else { return nil }
    store.save(image, photo: photo, size: size, look: look.name, file: file)
    return Thumbnail(image: image)
  }

  /// of one that is only looked at: nothing of it is kept on disk
  private static func browsed(_ photo: Int, size: Int) -> Thumbnail {
    guard let (path, orientation, isElsewhere) = BrowsedFiles.shared.look(photo) else { return Thumbnail(image: nil, state: .missing) }
    // reading it would download it
    guard !isElsewhere else { return Thumbnail(image: nil, state: .offline) }
    if let image = preview(PhotoLook(path: path, orientation: orientation), size: size) { return Thumbnail(image: image) }
    // no picture for its size in it: the system's reading, turned as the file says
    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size,
                   kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
    let image = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil)
      .flatMap { CGImageSourceCreateThumbnailAtIndex($0, CGImageSourceGetPrimaryImageIndex($0), options) }?.drawn()
    return Thumbnail(image: image, state: image == nil ? state(FileState(path: path)) : .ready)
  }

  func render(photo: Int, size: Int) -> Thumbnail {
    guard let look = PhotoLook(photo: photo) else { return Thumbnail(image: nil, state: .missing) }
    let file = look.file
    var width: Int32 = 0, height: Int32 = 0
    guard let pixels = dte_photo_render(Int32(photo), Int32(size), &width, &height) else {
      // its disk may have gone meanwhile
      return Thumbnail(image: nil, state: Self.state(FileState(path: look.path)))
    }
    let count = Int(width) * Int(height) * 4
    guard let data = CGDataProvider(dataInfo: nil, data: pixels, size: count,
                                    releaseData: { _, p, _ in dte_free(UnsafeMutableRawPointer(mutating: p)) }),
          let image = CGImage(width: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: Int(width) * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                              provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { return Thumbnail(image: nil, state: .damaged) }
    // an edit saved meanwhile may be in it, or not
    if let file, PhotoLook(photo: photo)?.name == look.name {
      store.save(image, photo: photo, size: size, look: look.name, file: file)
    }
    return Thumbnail(image: image)
  }

  /// of a photo that gave no picture
  static func state(_ file: FileState) -> Thumbnail.State {
    switch file {
    case .present: .damaged
    case .missing: .missing
    case .offline: .offline
    }
  }

  private static func preview(_ look: PhotoLook, size: Int) -> CGImage? {
    guard let data = look.embedded else { return nil }
    let source = CGImageSourceCreateWithData(data as CFData, nil)
    // turned by what the library says, which may not be what the preview does
    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size,
                   kCGImageSourceCreateThumbnailWithTransform: false] as CFDictionary
    guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
    // some cameras leave a tiny one
    if !look.isJPEG, max(image.width, image.height) * 2 < size { return nil }
    return image.drawn(look.orientation)
  }
}

private func shortHash(_ text: String) -> String {
  SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
}

extension CGImage {
  /// turned, in pixels that are decoded: drawing it costs the main thread no
  /// decoding
  func drawn(_ orientation: Orientation = .none) -> CGImage? {
    let space = colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    let (w, h) = orientation.swapsAxes ? (height, width) : (width, height)
    let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: info) else { return nil }
    // from the top left, as Orientation has it: x and y trade places after
    // the mirrorings
    c.translateBy(x: 0, y: CGFloat(h))
    c.scaleBy(x: 1, y: -1)
    if orientation.swapsAxes { c.concatenate(CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)) }
    if orientation.rawValue & Orientation.flipX != 0 {
      c.translateBy(x: CGFloat(width), y: 0)
      c.scaleBy(x: -1, y: 1)
    }
    if orientation.rawValue & Orientation.flipY != 0 {
      c.translateBy(x: 0, y: CGFloat(height))
      c.scaleBy(x: 1, y: -1)
    }
    c.translateBy(x: 0, y: CGFloat(height))
    c.scaleBy(x: 1, y: -1)
    c.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
    return c.makeImage()
  }
}

/// pictures on disk, for the next launch: a folder of files, which can be
/// deleted at any time. over its limit, those used longest ago go
final class ThumbnailStore: @unchecked Sendable {
  private struct Entry {
    let name: String
    let bytes: Int
    var used: Date
  }
  private let directory: URL
  private let limit: Int
  private let type: String
  private let lock = NSLock()
  // by photo. nil until the folder was read
  private var entries: [Int: [Entry]]?
  private var total = 0

  init(directory: URL, limit: Int, type: String = "jpg") { (self.directory, self.limit, self.type) = (directory, limit, type) }

  /// `file` nil: whatever the file was like
  func url(photo: Int, size: Int, look: String, file: String?) -> URL? {
    let prefix = "\(photo)-\(size)-\(look)-" + (file.map { "\($0).\(type)" } ?? "")
    let found = lock.withLock { () -> (String, Date)? in
      readFolder()
      guard let i = entries?[photo]?.firstIndex(where: { $0.name.hasPrefix(prefix) }) else { return nil }
      defer { entries![photo]![i].used = .now }
      return (entries![photo]![i].name, entries![photo]![i].used)
    }
    guard let (name, used) = found else { return nil }
    let url = directory.appending(path: name)
    // for the next launch, to the day
    if used.timeIntervalSinceNow < -86400 {
      try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path)
    }
    return url
  }

  /// one that cannot be read
  func drop(_ url: URL, photo: Int) { lock.withLock { remove(url.lastPathComponent, of: photo) } }

  func load(photo: Int, size: Int, look: String, file: String?) -> CGImage? {
    guard let url = url(photo: photo, size: size, look: look, file: file) else { return nil }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)?.drawn() else {
      drop(url, photo: photo)
      return nil
    }
    return image
  }

  /// in place of what the photo had at this size
  func save(_ image: CGImage, photo: Int, size: Int, look: String, file: String) {
    let data = NSMutableData()
    guard let to = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(to) else { return }
    save(data as Data, photo: photo, size: size, look: look, file: file)
  }

  func save(_ data: Data, photo: Int, size: Int, look: String, file: String) {
    let name = "\(photo)-\(size)-\(look)-\(file).\(type)"
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    // whole or not at all
    guard (try? data.write(to: directory.appending(path: name), options: .atomic)) != nil else { return }
    lock.withLock {
      readFolder()
      for old in entries?[photo] ?? [] where old.name.hasPrefix("\(photo)-\(size)-") { remove(old.name, of: photo, keepFile: old.name == name) }
      entries![photo, default: []].append(Entry(name: name, bytes: data.count, used: .now))
      total += data.count
      if total > limit { trim() }
    }
  }

  var bytes: Int { lock.withLock { readFolder(); return total } }

  /// those of photos the library does not have go. `known` is asked once it is
  /// known what the stores have, so that a photo added meanwhile is not taken for one
  static func sweep(_ stores: [ThumbnailStore], _ known: () async -> Set<Int>) async {
    let had = stores.map { store in store.lock.withLock { store.readFolder(); return Set(store.entries!.keys) } }
    guard had.contains(where: { !$0.isEmpty }) else { return }
    let known = await known()
    guard !known.isEmpty else { return }
    for (store, had) in zip(stores, had) {
      for photo in had.subtracting(known) {
        store.lock.withLock { for entry in store.entries?[photo] ?? [] { store.remove(entry.name, of: photo) } }
      }
    }
  }

  // the rest with the lock held

  private func readFolder() {
    guard entries == nil else { return }
    let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
    var found: [Int: [Entry]] = [:]
    for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? [] {
      guard url.pathExtension == type, let photo = url.lastPathComponent.split(separator: "-").first.flatMap({ Int($0) }),
            let v = try? url.resourceValues(forKeys: keys), let bytes = v.fileSize else { continue }
      found[photo, default: []].append(Entry(name: url.lastPathComponent, bytes: bytes, used: v.contentModificationDate ?? .distantPast))
      total += bytes
    }
    entries = found
  }

  private func remove(_ name: String, of photo: Int, keepFile: Bool = false) {
    guard let i = entries?[photo]?.firstIndex(where: { $0.name == name }) else { return }
    total -= entries![photo]!.remove(at: i).bytes
    if !keepFile { try? FileManager.default.removeItem(at: directory.appending(path: name)) }
  }

  // some room, so as not to be back at once
  private func trim() {
    for (photo, entry) in entries!.flatMap({ p, list in list.map { (p, $0) } }).sorted(by: { $0.1.used < $1.1.used }) {
      guard total > limit / 10 * 9 else { return }
      remove(entry.name, of: photo)
    }
  }
}
