import Foundation

/// named export settings. settings only, never which images: the same
/// preset serves one image or a batch
public struct ExportPreset: Codable, Equatable, Sendable, Identifiable {
  public var id: String
  public var name: String
  public var settings: ExportSettings

  public init(id: String = UUID().uuidString, name: String, settings: ExportSettings) {
    self.id = id
    self.name = name
    self.settings = settings
  }

  /// shipped with the app: it can be chosen and duplicated, never changed
  public var isBuiltIn: Bool { ExportPresets.builtIns.contains { $0.id == id } }

  /// the settings equal the preset's: they would export the same files
  public func matches(_ settings: ExportSettings) -> Bool {
    self.settings.comparable == settings.comparable
  }

  /// why the preset cannot be used in this build, if it cannot: its
  /// format is not compiled in
  public func unavailableReason(formats: [ExportFormat]) -> String? {
    guard !formats.isEmpty, !formats.contains(where: { $0.name == settings.format }) else { return nil }
    return "This build of darktable can’t export \(settings.format.uppercased()) files."
  }
}

extension ExportSettings {
  /// what decides the files written. a built-in profile keeps the file
  /// name of an earlier ICC choice in darktable's params, which it
  /// ignores (ColorProfile.selected), so only a file's name counts
  var comparable: ExportSettings {
    var s = self
    if s.profileType != ColorProfile.file { s.profileFilename = "" }
    return s
  }
}

/// the user's export presets after the built-ins, and the one used last.
/// kept per user, versioned so that a later build can add settings (they
/// take their defaults, ExportSettings.init(from:)) or fields without
/// losing what is stored
public struct ExportPresets: Equatable, Sendable {
  /// the user's own, in the order they were saved
  public private(set) var user: [ExportPreset] = []
  /// the preset exported with last, for File > Export with
  public var lastUsedID: String?

  public init(user: [ExportPreset] = [], lastUsedID: String? = nil) {
    self.user = user
    self.lastUsedID = lastUsedID
  }

  /// the version this build writes
  public static let version = 1

  public static let builtIns: [ExportPreset] = {
    var full = ExportSettings()
    full.format = "jpeg"
    full.quality = 92
    full.bitDepth = 8
    full.profileType = ColorProfile.srgb
    full.sizeMode = .original

    var web = full
    web.quality = 85
    web.sizeMode = .longEdge
    web.longEdge = 2048
    // a picture put online should not tell where it was taken
    web.includeLocation = false

    var tiff = ExportSettings()
    tiff.format = "tiff"
    tiff.bitDepth = 16
    tiff.profileType = adobeRGB
    tiff.sizeMode = .original

    return [
      ExportPreset(id: "builtin.full-size-jpeg", name: "Full Size JPEG", settings: full),
      ExportPreset(id: "builtin.web", name: "Web", settings: web),
      ExportPreset(id: "builtin.archive-tiff", name: "Archive TIFF", settings: tiff),
    ]
  }()

  /// darktable's DT_COLORSPACE_ADOBERGB
  static let adobeRGB = 2

  /// the built-ins, then the user's
  public var all: [ExportPreset] { Self.builtIns + user }

  public func preset(_ id: String?) -> ExportPreset? {
    guard let id else { return nil }
    return all.first { $0.id == id }
  }

  public var lastUsed: ExportPreset? { preset(lastUsedID) }

  public enum NameProblem: Equatable, Sendable { case empty, taken }

  /// why a name cannot be given to a preset (`except` being renamed)
  public func problem(naming name: String, except id: String? = nil) -> NameProblem? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty { return .empty }
    let taken = all.contains {
      $0.id != id && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
    return taken ? .taken : nil
  }

  /// a new preset of these settings, nil for a name that cannot be used
  @discardableResult
  public mutating func add(name: String, settings: ExportSettings) -> ExportPreset? {
    guard problem(naming: name) == nil else { return nil }
    let preset = ExportPreset(name: name.trimmingCharacters(in: .whitespacesAndNewlines), settings: settings)
    user.append(preset)
    return preset
  }

  /// a user preset takes these settings. false for a built-in
  @discardableResult
  public mutating func update(_ id: String, settings: ExportSettings) -> Bool {
    guard let i = user.firstIndex(where: { $0.id == id }) else { return false }
    user[i].settings = settings
    return true
  }

  /// false for a built-in or a name that cannot be used
  @discardableResult
  public mutating func rename(_ id: String, to name: String) -> Bool {
    guard let i = user.firstIndex(where: { $0.id == id }), problem(naming: name, except: id) == nil
    else { return false }
    user[i].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return true
  }

  /// false for a built-in
  @discardableResult
  public mutating func delete(_ id: String) -> Bool {
    guard let i = user.firstIndex(where: { $0.id == id }) else { return false }
    user.remove(at: i)
    if lastUsedID == id { lastUsedID = nil }
    return true
  }

  /// a name for a copy of a preset that no preset has: "Web Copy",
  /// "Web Copy 2", as Finder names duplicates
  public func copyName(of name: String) -> String {
    let base = "\(name) Copy"
    if problem(naming: base) == nil { return base }
    var n = 2
    while problem(naming: "\(base) \(n)") != nil { n += 1 }
    return "\(base) \(n)"
  }

  // MARK: storage

  /// what is stored. presets that do not decode are dropped one by one,
  /// never the whole list
  struct Stored: Codable {
    var version: Int
    var presets: [Lossy]
    var lastUsed: String?
  }

  struct Lossy: Codable {
    var preset: ExportPreset?
    init(_ preset: ExportPreset) { self.preset = preset }
    init(from decoder: Decoder) throws { preset = try? ExportPreset(from: decoder) }
    func encode(to encoder: Encoder) throws { try preset.encode(to: encoder) }
  }

  public init(json data: Data) {
    guard let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
    // a built-in's id, should one have been stored, stays the built-in's
    user = stored.presets.compactMap(\.preset).filter { !$0.isBuiltIn }
    lastUsedID = stored.lastUsed
  }

  public var json: Data {
    let stored = Stored(version: Self.version, presets: user.map(Lossy.init), lastUsed: lastUsedID)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return (try? encoder.encode(stored)) ?? Data()
  }

  public static func load(from defaults: UserDefaults = .standard) -> ExportPresets {
    defaults.data(forKey: defaultsKey).map(ExportPresets.init(json:)) ?? ExportPresets()
  }

  public func save(to defaults: UserDefaults = .standard) {
    defaults.set(json, forKey: Self.defaultsKey)
  }

  static let defaultsKey = "exportPresets"
}
