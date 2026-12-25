import CDTEngine
import Foundation

/// which of a photo's settings are copied: the Adjust panel's groups, the crop
/// with its angle, and every other module
public struct SettingsGroups: OptionSet, Hashable, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let light = SettingsGroups(rawValue: DTE_PART_LIGHT), whiteBalance = SettingsGroups(rawValue: DTE_PART_WHITE_BALANCE)
  public static let color = SettingsGroups(rawValue: DTE_PART_COLOR), film = SettingsGroups(rawValue: DTE_PART_FILM)
  public static let crop = SettingsGroups(rawValue: DTE_PART_CROP), other = SettingsGroups(rawValue: DTE_PART_OTHER)

  /// as the menu lists them
  public static let each: [(group: SettingsGroups, title: String)] = [
    (.light, "Light"), (.whiteBalance, "White Balance"), (.color, "Color"), (.film, "Film"), (.crop, "Crop"),
    (.other, "Other Modules"),
  ]
  public static let all: SettingsGroups = [.light, .whiteBalance, .color, .film, .crop, .other]
  /// a crop is made for the one photo
  public static let standard = all.subtracting(.crop)

  /// in the user's defaults
  public static let storeKey = "copiedSettings"
  public static func load(from defaults: UserDefaults = .standard) -> SettingsGroups {
    (defaults.object(forKey: storeKey) as? Int).map { SettingsGroups(rawValue: $0).intersection(.all) } ?? .standard
  }
  public func save(to defaults: UserDefaults = .standard) { defaults.set(rawValue, forKey: Self.storeKey) }
}

/// a photo's edit settings as they were when they were copied
public final class CopiedEdit: @unchecked Sendable {
  let handle: OpaquePointer
  // until the copy is complete
  private var session: EditSession?

  /// of a photo that is not open: from a worker, it decodes the photo. nil if
  /// that cannot be read
  public init?(photo: Int) {
    guard let handle = dte_photo_copy_edit(Int32(photo)) else { return nil }
    self.handle = handle
  }

  /// of the open photo with all that was changed so far. it waits for nothing;
  /// ready() completes it
  public init?(_ session: EditSession) {
    guard let handle = dte_session_copy_edit(session.handle) else { return nil }
    (self.handle, self.session) = (handle, session)
  }

  deinit { dte_copied_free(handle) }

  /// once, from a worker, before anything else: it waits for a render pass
  public func ready() -> Bool {
    guard let session else { return true }
    session.sync()
    self.session = nil
    return dte_copied_ready(handle) != 0
  }

  public var photo: Int { Int(dte_copied_image(handle)) }

  /// modules that are on there and stay there: with a mask, or strokes, drawn on
  /// that photo
  public func leftOut(of groups: SettingsGroups) -> [String] {
    let names: [String] = decoded(dte_copied_left_out_json(handle, UInt32(groups.rawValue))) ?? []
    return names.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
  }
}

/// what became of one photo
public enum PasteOutcome: Int, Sendable {
  case done, unchanged, gone, unreadable, inUse, notSaved, noSidecar

  init(_ result: Int32) { self = PasteOutcome(rawValue: Int(result)) ?? .notSaved }

  public var isDone: Bool { self == .done || self == .noSidecar }
  /// nil: there is nothing to tell
  var reason: String? {
    switch self {
    case .done, .unchanged: nil
    case .gone: "It is no longer in the library."
    case .unreadable: "It can’t be read."
    case .inUse: "It was in use."
    case .notSaved: "The library could not be written. The photo is as it was."
    case .noSidecar: "It has the settings, but its sidecar file could not be written."
    }
  }
}

/// one photo's edit changed: from a worker, but for queue()
enum EditPaste {
  typealias Result = (outcome: PasteOutcome, kept: Int32)

  static func paste(_ copied: CopiedEdit, _ groups: SettingsGroups, into photo: Int) -> Result {
    var kept: Int32 = 0
    let result = dte_photo_paste(Int32(photo), copied.handle, UInt32(groups.rawValue), &kept)
    return (PasteOutcome(result), kept)
  }

  /// into an open photo
  final class Prepared: @unchecked Sendable {
    private let session: EditSession, paste: OpaquePointer
    init(_ copied: CopiedEdit, _ groups: SettingsGroups, into session: EditSession) {
      self.session = session
      paste = dte_session_prepare_paste(session.handle, copied.handle, UInt32(groups.rawValue))
    }
    func queue() { dte_session_queue_paste(session.handle, paste) }
    /// once, queued or not
    func finish(before: EditSession.Checkpoint?) -> Result {
      var kept: Int32 = 0
      return (PasteOutcome(dte_session_finish_paste(session.handle, paste, before?.id ?? 0, &kept)), kept)
    }
  }

  /// the open photo went from there to its other edit
  static func exchange(_ kept: Int32, from: EditSession.Checkpoint) -> Result {
    var kept = kept
    return (PasteOutcome(dte_session_exchange_kept(from.session.handle, from.id, &kept)), kept)
  }

  /// the kept edit comes back, and the one it takes the place of is kept
  static func putBack(_ kept: Int32, to photo: Int, _ session: EditSession?) -> Result {
    var kept = kept
    let result = session.map { dte_session_put_back($0.handle, &kept) } ?? dte_photo_put_back_edit(Int32(photo), &kept)
    return (PasteOutcome(result), kept)
  }
}
