import CDTEngine
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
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
  public let state: State

  init(image: CGImage?, state: State = .ready) { (self.image, self.state) = (image, state) }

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

/// thumbnails of the library's photos. one without an edit shows the picture
/// its camera left in the file, as darktable's lighttable does by default
struct LibraryThumbnails: ThumbnailMaker {
  let store: ThumbnailStore

  /// what a photo's thumbnail depends on
  private struct Look {
    let path: String
    let orientation: Orientation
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
  }

  func quick(photo: Int, size: Int) -> Thumbnail? {
    guard let look = Look(photo: photo) else { return Thumbnail(image: nil, state: .missing) }
    guard let file = Self.version(ofFile: look.path) else {
      let kept = store.load(photo: photo, size: size, look: look.name, file: nil)
      return Thumbnail(image: kept, state: FileState(path: look.path) == .offline ? .offline : .missing)
    }
    if let kept = store.load(photo: photo, size: size, look: look.name, file: file) { return Thumbnail(image: kept) }
    guard !look.isRendered, let image = Self.preview(look.path, size: size, look.orientation) else { return nil }
    store.save(image, photo: photo, size: size, look: look.name, file: file)
    return Thumbnail(image: image)
  }

  func render(photo: Int, size: Int) -> Thumbnail {
    guard let look = Look(photo: photo) else { return Thumbnail(image: nil, state: .missing) }
    let file = Self.version(ofFile: look.path)
    var width: Int32 = 0, height: Int32 = 0
    guard let pixels = dte_photo_render(Int32(photo), Int32(size), &width, &height) else {
      return Thumbnail(image: nil, state: file == nil ? .missing : .damaged)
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
    if let file, Look(photo: photo)?.name == look.name {
      store.save(image, photo: photo, size: size, look: look.name, file: file)
    }
    return Thumbnail(image: image)
  }

  /// changes when the file is written again; nil without a file
  private static func version(ofFile path: String) -> String? {
    var s = stat()
    guard stat(path, &s) == 0 else { return nil }
    return shortHash("\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)|\(s.st_size)")
  }

  private static func preview(_ path: String, size: Int, _ orientation: Orientation) -> CGImage? {
    let isJPEG = ["jpg", "jpeg"].contains((path as NSString).pathExtension.lowercased())
    let source: CGImageSource?
    if isJPEG {
      source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil)
    } else {
      var count = 0
      guard let bytes = dte_embedded_preview(path, &count) else { return nil }
      source = CGImageSourceCreateWithData(Data(bytesNoCopy: bytes, count: count, deallocator: .custom { p, _ in dte_free(p) }) as CFData, nil)
    }
    // turned by what the library says, which may not be what the preview does
    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size,
                   kCGImageSourceCreateThumbnailWithTransform: false] as CFDictionary
    guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
    // some cameras leave a tiny one
    if !isJPEG, max(image.width, image.height) * 2 < size { return nil }
    return image.drawn(orientation)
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

/// thumbnails on disk, for the next launch: a folder of JPEGs, which can be
/// deleted at any time. over its limit, those used longest ago go
final class ThumbnailStore: @unchecked Sendable {
  private struct Entry {
    let name: String
    let bytes: Int
    var used: Date
  }
  private let directory: URL
  private let limit: Int
  private let lock = NSLock()
  // by photo. nil until the folder was read
  private var entries: [Int: [Entry]]?
  private var total = 0

  init(directory: URL, limit: Int) { (self.directory, self.limit) = (directory, limit) }

  /// `file` nil: whatever the file was like
  func load(photo: Int, size: Int, look: String, file: String?) -> CGImage? {
    let prefix = "\(photo)-\(size)-\(look)-" + (file.map { $0 + ".jpg" } ?? "")
    let found = lock.withLock { () -> (String, Date)? in
      readFolder()
      guard let i = entries?[photo]?.firstIndex(where: { $0.name.hasPrefix(prefix) }) else { return nil }
      defer { entries![photo]![i].used = .now }
      return (entries![photo]![i].name, entries![photo]![i].used)
    }
    guard let (name, used) = found else { return nil }
    let url = directory.appending(path: name)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)?.drawn() else {
      lock.withLock { remove(name, of: photo) }
      return nil
    }
    // for the next launch, to the day
    if used.timeIntervalSinceNow < -86400 {
      try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path)
    }
    return image
  }

  /// in place of what the photo had at this size
  func save(_ image: CGImage, photo: Int, size: Int, look: String, file: String) {
    let data = NSMutableData()
    guard let to = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(to) else { return }
    let name = "\(photo)-\(size)-\(look)-\(file).jpg"
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    // whole or not at all
    guard (try? (data as Data).write(to: directory.appending(path: name), options: .atomic)) != nil else { return }
    lock.withLock {
      readFolder()
      for old in entries?[photo] ?? [] where old.name.hasPrefix("\(photo)-\(size)-") { remove(old.name, of: photo, keepFile: old.name == name) }
      entries![photo, default: []].append(Entry(name: name, bytes: data.length, used: .now))
      total += data.length
      if total > limit { trim() }
    }
  }

  var bytes: Int { lock.withLock { readFolder(); return total } }

  // the rest with the lock held

  private func readFolder() {
    guard entries == nil else { return }
    let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
    var found: [Int: [Entry]] = [:]
    for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? [] {
      guard url.pathExtension == "jpg", let photo = url.lastPathComponent.split(separator: "-").first.flatMap({ Int($0) }),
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
