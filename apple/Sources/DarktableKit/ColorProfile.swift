import CDTEngine

/// a profile darktable can convert to, as colorout's type and filename
/// params name it
public struct ColorProfile: Decodable, Sendable, Hashable, Identifiable {
  /// darktable's dt_colorspaces_color_profile_type_t
  public let type: Int
  /// the ICC file, for type `file` only
  public let filename: String
  /// as darktable's menus show it
  public let name: String

  public var id: Self { self }

  public static let file = Int(DTE_COLORSPACE_FILE)
  public static let srgb = Int(DTE_COLORSPACE_SRGB)

  public init(type: Int, filename: String, name: String) {
    self.type = type
    self.filename = filename
    self.name = name
  }

  /// the profile a type and filename pair names, as colorout's gui_update
  /// finds it: only an ICC file is told apart by its name, since a built-in
  /// profile leaves the filename of an earlier choice in place
  public static func selected(in profiles: [ColorProfile], type: Int, filename: String) -> ColorProfile? {
    profiles.first { $0.type == type && (type != file || $0.filename == filename) }
  }
}
