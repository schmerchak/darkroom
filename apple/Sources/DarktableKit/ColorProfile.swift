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
  public static let linearRec2020 = Int(DTE_COLORSPACE_LIN_REC2020)
  public static let embeddedICC = Int(DTE_COLORSPACE_EMBEDDED_ICC)
  public static let standardMatrix = Int(DTE_COLORSPACE_STANDARD_MATRIX)

  /// darktable's "BRG (for testing)" and "linear infrared BGR"
  public static let testing: Set<Int> = [Int(DTE_COLORSPACE_BRG), Int(DTE_COLORSPACE_INFRARED)]

  /// the profiles a menu offers: darktable's list without its test
  /// profiles, unless the edit uses one (UI principles: hide what is not
  /// needed now)
  public static func offered(_ profiles: [ColorProfile], selected: ColorProfile?) -> [ColorProfile] {
    profiles.filter { !testing.contains($0.type) || $0 == selected }
  }

  public init(type: Int, filename: String, name: String) {
    self.type = type
    self.filename = filename
    self.name = name
  }

  /// the profile a type and filename pair names, as colorin's and
  /// colorout's gui_update find it: only an ICC file is told apart by its
  /// name, since a built-in profile leaves the filename of an earlier
  /// choice in place. files are compared by base name, as params may hold
  /// either a path or a base name (dt_colorspaces_is_profile_equal)
  public static func selected(in profiles: [ColorProfile], type: Int, filename: String) -> ColorProfile? {
    let name = baseName(filename)
    return profiles.first { $0.type == type && (type != file || baseName($0.filename) == name) }
  }

  private static func baseName(_ path: String) -> Substring {
    path.split(separator: "/", omittingEmptySubsequences: false).last ?? ""
  }
}

/// where a module's params name a profile: a type and, for an ICC file,
/// a file name
public enum ProfileSlot: Sendable, CaseIterable {
  /// colorin's input profile
  case input
  /// colorin's working profile
  case work
  /// colorout's export profile
  case export

  public var op: String { self == .export ? "colorout" : "colorin" }
  public var typeField: String { self == .work ? "type_work" : "type" }
  public var fileField: String { self == .work ? "filename_work" : "filename" }
}
