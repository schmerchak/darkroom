import CDTEngine
import Foundation

/// a format darktable can export to, as this build has it
public struct ExportFormat: Decodable, Sendable, Hashable, Identifiable {
  public struct Quality: Decodable, Sendable, Hashable {
    public let min: Int
    public let max: Int
    public let `default`: Int
  }
  public struct Depth: Decodable, Sendable, Hashable {
    public let bits: Int
    public let float: Bool
  }
  /// darktable's name for it, "jpeg"
  public let name: String
  public let label: String
  public let `extension`: String
  /// for a format that has a quality setting
  public let quality: Quality?
  public let depths: [Depth]
  /// the default bits per channel
  public let depth: Int

  public var id: String { name }

  /// the bit depth to use for a wanted one: it, if the format has it
  public func depth(for wanted: Int) -> Int {
    depths.contains { $0.bits == wanted } ? wanted : depth
  }
}

/// how an export is made, for any number of images: never which images.
/// one value, so that a preset can hold it whole. decoding fills what an
/// older value lacks with its default
public struct ExportSettings: Codable, Equatable, Sendable {
  public enum SizeMode: String, Codable, Sendable, CaseIterable {
    case original, longEdge, percent
  }
  /// what to do when a file of that name exists: darktable's options
  public enum Conflict: String, Codable, Sendable, CaseIterable {
    case uniqueName, overwrite, skip
  }

  public var format = "jpeg"
  public var quality = 92
  public var bitDepth = 8
  public var sizeMode = SizeMode.original
  /// pixels, for sizeMode longEdge
  public var longEdge = 2048
  /// for sizeMode percent
  public var percent = 50
  /// longEdge may enlarge a smaller image
  public var allowEnlarging = false
  /// darktable's profile type and ICC file name; `ExportSettings.imageProfile`
  /// for the image's own (output color profile's)
  public var profileType = ColorProfile.srgb
  public var profileFilename = ""
  /// EXIF, darktable's metadata, tags and edit history
  public var includeMetadata = true
  public var includeLocation = true
  /// the folder's path
  public var folder = URL.picturesDirectory.path
  /// darktable's variables, without an extension: the format adds it
  public var template = "$(FILE_NAME)"
  public var conflict = Conflict.uniqueName
  /// new photos in Photos, and no files in the folder
  public var toPhotos = false

  /// darktable's DT_COLORSPACE_NONE: what the image's output color profile
  /// module sets
  public static let imageProfile = -1

  /// what the two sizes can be. 65535: a JPEG gets no larger
  public static let longEdges = 1...65535, percents = 1...100

  /// a size as it is typed: the number, and the text, which follows where the
  /// number may not go there. nil for what is no number, as an empty field
  public static func typed(_ text: String, in range: ClosedRange<Int>) -> (value: Int, text: String)? {
    guard let number = Double(text.trimmingCharacters(in: .whitespaces)), number.isFinite else { return nil }
    let value = Int(min(max(number.rounded(), Double(range.lowerBound)), Double(range.upperBound)))
    return (value, Double(value) == number ? text : String(value))
  }

  public init() {}

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let d = ExportSettings()
    format = try c.decodeIfPresent(String.self, forKey: .format) ?? d.format
    quality = try c.decodeIfPresent(Int.self, forKey: .quality) ?? d.quality
    bitDepth = try c.decodeIfPresent(Int.self, forKey: .bitDepth) ?? d.bitDepth
    sizeMode = (try? c.decodeIfPresent(SizeMode.self, forKey: .sizeMode)) ?? d.sizeMode
    longEdge = (try c.decodeIfPresent(Int.self, forKey: .longEdge) ?? d.longEdge).held(to: Self.longEdges)
    percent = (try c.decodeIfPresent(Int.self, forKey: .percent) ?? d.percent).held(to: Self.percents)
    allowEnlarging = try c.decodeIfPresent(Bool.self, forKey: .allowEnlarging) ?? d.allowEnlarging
    profileType = try c.decodeIfPresent(Int.self, forKey: .profileType) ?? d.profileType
    profileFilename = try c.decodeIfPresent(String.self, forKey: .profileFilename) ?? d.profileFilename
    includeMetadata = try c.decodeIfPresent(Bool.self, forKey: .includeMetadata) ?? d.includeMetadata
    includeLocation = try c.decodeIfPresent(Bool.self, forKey: .includeLocation) ?? d.includeLocation
    folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? d.folder
    template = try c.decodeIfPresent(String.self, forKey: .template) ?? d.template
    conflict = (try? c.decodeIfPresent(Conflict.self, forKey: .conflict)) ?? d.conflict
    toPhotos = try c.decodeIfPresent(Bool.self, forKey: .toPhotos) ?? d.toPhotos
  }

  /// the settings as the engine takes them (dtengine.h, export)
  public var engineJSON: String {
    var o: [String: JSONValue] = [
      "format": .string(format),
      "quality": .number(Double(quality)),
      "depth": .number(Double(bitDepth)),
      "upscale": .bool(sizeMode == .longEdge && allowEnlarging),
      "profile_type": .number(Double(profileType)),
      "profile_filename": .string(profileFilename),
      "metadata": .bool(includeMetadata),
      "location": .bool(includeLocation),
      "folder": .string(folder),
      "template": .string(template),
      "on_conflict": .string(conflict == .uniqueName ? "unique" : conflict.rawValue),
    ]
    switch sizeMode {
    case .original: break
    case .longEdge: o["max_size"] = .number(Double(longEdge.held(to: Self.longEdges)))
    case .percent: o["scale"] = .number(Double(percent.held(to: Self.percents)) / 100)
    }
    return JSONValue.object(o).text
  }

  /// the last settings used, kept per user rather than per image
  public static func load(from defaults: UserDefaults = .standard) -> ExportSettings {
    guard let data = defaults.data(forKey: defaultsKey),
          let settings = try? JSONDecoder().decode(ExportSettings.self, from: data)
    else { return ExportSettings() }
    return settings
  }

  public func save(to defaults: UserDefaults = .standard) {
    if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
  }

  static let defaultsKey = "exportSettings"
}

/// what an export did, image by image
public struct ExportResult: Decodable, Sendable, Equatable {
  public struct Image: Decodable, Sendable, Equatable {
    public enum Status: String, Decodable, Sendable { case exported, skipped, failed, canceled }
    public let source: String
    public let status: Status
    public let files: [String]
    public let error: String?
    /// it was edited after the export began and before its turn, and has that
    public let changed: Bool?

    init(source: String, status: Status, files: [String], error: String?, changed: Bool? = nil) {
      (self.source, self.status, self.files, self.error, self.changed) = (source, status, files, error, changed)
    }
  }
  public let canceled: Bool
  public let images: [Image]

  public var files: [String] { images.flatMap(\.files) }
  public var failures: [Image] { images.filter { $0.status == .failed } }

  /// `json`: the engine's. if it cannot be read, nothing of `paths` counts as
  /// exported
  init(json: Data?, of paths: [String]) {
    self = json.flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
      ?? Self(canceled: false, images: paths.map {
        Image(source: $0, status: .failed, files: [], error: "darktable did not say what became of the export. Look for the files in the folder.")
      })
  }

  init(canceled: Bool, images: [Image]) { (self.canceled, self.images) = (canceled, images) }
}

/// an export of a list of images, run on a worker
public final class ExportJob: @unchecked Sendable {
  private let handle: OpaquePointer
  private let paths: [String]
  public var count: Int { paths.count }

  init?(settings: ExportSettings, paths: [String], first: Int) {
    guard let handle = withCStrings(paths, { dte_export_new(settings.engineJSON, $0, Int32(paths.count), Int32(first)) })
    else { return nil }
    self.handle = handle
    self.paths = paths
  }
  deinit { dte_export_free(handle) }

  /// export, blocking: on a worker. once only
  public func run(each: (Int, ExportResult.Image) -> Void) -> ExportResult {
    withoutActuallyEscaping(each) { each in
      let after = After { [handle] in
        guard let image: ExportResult.Image = decoded(dte_export_image_json(handle, Int32($0))) else { return }
        each($0, image)
      }
      dte_export_run(handle, { Unmanaged<After>.fromOpaque($1!).takeUnretainedValue().call(Int($0)) },
                     Unmanaged.passUnretained(after).toOpaque())
      withExtendedLifetime(after) {}
    }
    return ExportResult(json: engineData(dte_export_result_json(handle)), of: paths)
  }

  private final class After {
    let call: (Int) -> Void
    init(_ call: @escaping (Int) -> Void) { self.call = call }
  }

  /// stop before the next image; an image being rendered is finished, but
  /// not written: a file it was to replace stays. any thread
  public func cancel() { dte_export_cancel(handle) }

  /// images done, exported or not. any thread
  public var done: Int { Int(dte_export_done(handle)) }

  /// the one being exported, by its place in the list. any thread
  public var at: Int? {
    let at = Int(dte_export_at(handle))
    return at < 0 ? nil : at
  }
}

extension Engine {
  /// the formats this build exports to, in the menu's order
  public func exportFormats() -> [ExportFormat] {
    decoded(dte_export_formats_json()) ?? []
  }

  /// per image, the files it would be written to now: the template
  /// expanded and the conflict policy applied, empty where it would be
  /// skipped. it reads the library and the disk: off the main thread
  public func exportNames(_ settings: ExportSettings, paths: [String]) -> [[String]]? {
    decoded(withCStrings(paths) { dte_export_names_json(settings.engineJSON, $0, Int32(paths.count)) })
  }

  /// an export of these images, each from its history as saved: save an
  /// open session first. `first` is the place of the one that goes ahead. it
  /// reads the library: off the main thread. nil for settings the engine refuses
  public func export(_ settings: ExportSettings, paths: [String], first: Int = 0) -> ExportJob? {
    ExportJob(settings: settings, paths: paths, first: first)
  }
}

/// the strings as a C array, for the call's duration
private func withCStrings<R>(_ strings: [String],
                             _ body: (UnsafePointer<UnsafePointer<CChar>?>) -> R) -> R {
  let copies = strings.map { strdup($0) }
  defer { copies.forEach { free($0) } }
  // ended by a NULL, which also gives an empty list an address
  let pointers = copies.map { UnsafePointer($0) } + [nil]
  return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
}
