import CDTEngine
import Foundation

/// what the Info pane shows of a photo: how it was taken, and what was
/// written about it (dte_session_metadata_json()). what is not known is nil
public struct PhotoInfo: Equatable, Sendable {
  /// a text field of darktable's, with a value
  public struct Text: Decodable, Equatable, Sendable {
    /// its XMP key
    public let key: String
    /// darktable's name for it
    public let name: String
    public var value: String
  }

  /// what the engine tells
  struct Read: Decodable, Equatable, Sendable {
    var maker, camera, lens: String?
    var width, height: Double?
    var iso, focalLength, aperture, shutter, bias: Double?
    var program, metering, flash, whiteBalance: String?
    var focusDistance, cropFactor, highlightPreservation: Double?
    var focusedAtInfinity: Bool?
    var captured: String?
    var imported, exported: Double?
    var latitude, longitude, altitude: Double?
    var texts: [Text] = []
    var tags: [String] = []
  }

  /// the text fields that can be edited, in the pane's order
  public enum Field: String, CaseIterable, Sendable {
    case title = "Xmp.dc.title"
    case caption = "Xmp.dc.description"
    case copyright = "Xmp.dc.rights"
    case creator = "Xmp.dc.creator"

    public var key: String { rawValue }
    /// the label, and the undo step's name
    public var name: String {
      switch self {
      case .title: "Title"
      case .caption: "Caption"
      case .copyright: "Copyright"
      case .creator: "Creator"
      }
    }

    /// a text as the field keeps it: no space around it, in all but a
    /// caption no line breaks, and no control characters, which pasted text
    /// may have and XML cannot hold
    public func cleaned(_ text: String) -> String {
      let lines = text.split(omittingEmptySubsequences: self != .caption, whereSeparator: \.isNewline)
      let one = lines.joined(separator: self == .caption ? "\n" : " ")
      let kept = one.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control }
      return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }

  var read = Read()
  public private(set) var path = ""
  private var bytes: Int64?

  public init() {}

  init(_ read: Read, path: String) {
    self.read = read
    self.path = path
    bytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value
  }

  public subscript(field: Field) -> String {
    get { read.texts.first { $0.key == field.key }?.value ?? "" }
    set {
      let i = read.texts.firstIndex { $0.key == field.key }
      if newValue.isEmpty {
        if let i { read.texts.remove(at: i) }
      } else if let i {
        read.texts[i].value = newValue
      } else {
        read.texts.append(Text(key: field.key, name: field.name, value: newValue))
      }
    }
  }

  /// whole paths, by name, with "|" between the levels
  public private(set) var tags: [String] {
    get { read.tags }
    set { read.tags = newValue }
  }

  public mutating func setTag(_ tag: String, attached: Bool) {
    tags.removeAll { $0 == tag }
    if attached { tags = (tags + [tag]).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
  }

  public var fileName: String { (path as NSString).lastPathComponent }
  /// for the badge
  public var fileType: String { (path as NSString).pathExtension.uppercased() }
  public var fileSize: String? { bytes?.formatted(.byteCount(style: .file)) }

  /// "Sony ILCE-7CM2": the maker once
  public var camera: String? {
    guard let camera = read.camera else { return read.maker }
    guard let maker = read.maker, !camera.lowercased().hasPrefix(maker.lowercased()) else { return camera }
    return "\(maker) \(camera)"
  }

  public var lens: String? { read.lens }

  public var pixels: String? {
    guard let w = read.width, let h = read.height else { return nil }
    return "\(Int(w)) × \(Int(h))"
  }

  public var exposure: ExposureInfo {
    ExposureInfo(iso: read.iso ?? 0, focalLength: read.focalLength ?? 0, aperture: read.aperture ?? 0,
                 shutter: read.shutter ?? 0)
  }

  /// a label and its value
  public struct Row: Equatable, Sendable, Identifiable {
    public let label: String
    public let value: String
    public var id: String { label }
  }

  /// the summary card's, in Lightroom's order
  public var summary: [Row] {
    let texts = Dictionary(uniqueKeysWithValues: exposure.items.map { ($0.name, $0.text) })
    return [("Focal length", "Focal length"), ("Shutter speed", "Shutter speed"), ("Aperture", "Aperture"),
            ("ISO", "Sensitivity")].compactMap { label, name in
      texts[name].map { Row(label: label, value: label == "ISO" ? String($0.dropFirst(4)) : $0) }
    }
  }

  /// the camera's clock, in the user's format. no time zone: the camera
  /// tells none, and it is shown as it was there
  public func captured(locale: Locale = .current) -> String? {
    guard let text = read.captured else { return nil }
    let n = text.split { !$0.isNumber }.compactMap { Int($0) }
    guard n.count >= 6 else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    guard let date = calendar.date(from: DateComponents(year: n[0], month: n[1], day: n[2], hour: n[3], minute: n[4],
                                                        second: n[5])) else { return nil }
    return date.formatted(Date.FormatStyle(date: .long, time: .standard, locale: locale, timeZone: .gmt))
  }

  /// as Preview gives it: degrees, minutes and seconds
  public var location: String? {
    guard let latitude = read.latitude, let longitude = read.longitude else { return nil }
    func text(_ degrees: Double, _ positive: String, _ negative: String) -> String {
      // in tenths of a second first, so that 59.96 is not written 60.0
      let tenths = Int((abs(degrees) * 36000).rounded())
      let seconds = (Double(tenths % 600) / 10).formatted(.number.precision(.fractionLength(1)))
      return "\(tenths / 36000)° \(tenths / 600 % 60)′ \(seconds)″ \(degrees < 0 ? negative : positive)"
    }
    return "\(text(latitude, "N", "S")), \(text(longitude, "E", "W"))"
  }

  /// the file, and when and where the photo was taken
  public func file(locale: Locale = .current) -> [Row] {
    [("File name", path.isEmpty ? nil : fileName), ("Captured", captured(locale: locale)), ("Location", location)]
      .compactMap { label, value in value.map { Row(label: label, value: $0) } }
  }

  /// the rest of what is known
  public func more(locale: Locale = .current) -> [Row] {
    func number(_ v: Double, _ digits: Int, sign: Bool = false) -> String {
      v.formatted(.number.precision(.fractionLength(0...digits))
        .sign(strategy: sign ? .always(includingZero: false) : .automatic).locale(locale))
    }
    func date(_ seconds: Double?) -> String? {
      seconds.map { Date(timeIntervalSince1970: $0)
        .formatted(Date.FormatStyle(date: .long, time: .shortened, locale: locale)) }
    }
    let rows: [(String, String?)] = [
      ("Exposure bias", read.bias.map { "\(number($0, 2, sign: true)) EV" }),
      ("Program", read.program),
      ("Metering", read.metering),
      ("Flash", read.flash),
      ("White balance", read.whiteBalance),
      ("Focus distance", read.focusedAtInfinity == true ? "Infinity" : read.focusDistance.map { "\(number($0, 2)) m" }),
      ("Crop factor", read.cropFactor.map { "\(number($0, 2))×" }),
      ("Highlight preservation", read.highlightPreservation.map { "\(number($0, 2)) EV" }),
      ("Altitude", read.altitude.map { "\(number($0, 0)) m" }),
    ] + read.texts.filter { Field(rawValue: $0.key) == nil }.map { (DisplayText.sentence($0.name), $0.value) } + [
      ("Added", date(read.imported)),
      ("Exported", date(read.exported)),
      ("Folder", path.isEmpty ? nil
        : ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath),
    ]
    return rows.compactMap { label, value in value.map { Row(label: label, value: $0) } }
  }
}

/// tags as typed
public enum Tag {
  /// darktable's own, never shown or made
  static let own = "darktable|"
  /// what darktable reads back of a tag in a sidecar
  static let bytes = 1000

  /// the tags in a typed text: split at commas, as darktable and Lightroom
  /// split them, with "|" between a tag's levels. one the library has in
  /// other letter case is that one
  public static func parse(_ text: String, known: [String] = []) -> [String] {
    var tags: [String] = []
    for part in text.split(whereSeparator: { $0 == "," || $0.isNewline }) {
      let levels = part.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
      let typed = levels.joined(separator: "|").replacing("\t", with: " ").precomposedStringWithCanonicalMapping
      guard !typed.isEmpty, typed.utf8.count <= bytes, !typed.lowercased().hasPrefix(own) else { continue }
      let tag = known.contains(typed) ? typed
        : known.first { $0.compare(typed, options: .caseInsensitive) == .orderedSame } ?? typed
      if !tags.contains(tag) { tags.append(tag) }
    }
    return tags
  }

  /// what to complete a typed text to: the library's tags with a level that
  /// starts with it, in the library's order, but for those attached
  public static func completions(of text: String, known: [String], attached: [String], limit: Int = 8) -> [String] {
    let typed = text.trimmingCharacters(in: .whitespaces)
    guard !typed.isEmpty else { return [] }
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .anchored]
    return Array(known.lazy.filter { tag in
      !attached.contains(tag) && (tag.range(of: typed, options: options) != nil
        || tag.split(separator: "|").contains { $0.range(of: typed, options: options) != nil })
    }.prefix(limit))
  }

  /// a tag as shown: its levels, with the arrows a menu path has
  public static func shown(_ tag: String) -> String { tag.replacing("|", with: " › ") }
}

/// something of a photo's metadata set
public enum MetadataChange: Equatable, Sendable {
  case text(PhotoInfo.Field, String)
  case tag(String, attached: Bool)

  /// a later change with the same subject stands in for this one
  func replaces(_ other: MetadataChange) -> Bool {
    switch (self, other) {
    case (.text(let a, _), .text(let b, _)): a == b
    case (.tag(let a, _), .tag(let b, _)): a == b
    default: false
    }
  }
}

extension EditSession {
  /// what the library and the file say of the photo. it waits for a write
  /// to the library: off the main thread
  public func photoInfo(path: String) -> PhotoInfo {
    guard let json = dte_session_metadata_json(handle) else { return PhotoInfo() }
    defer { dte_free(json) }
    let data = Data(bytes: json, count: strlen(json))
    return (try? JSONDecoder().decode(PhotoInfo.Read.self, from: data)).map { PhotoInfo($0, path: path) } ?? PhotoInfo()
  }

  /// write a change to the library and the sidecar: off the main thread.
  /// false if either could not be written
  func write(_ change: MetadataChange) -> Bool {
    switch change {
    case .text(let field, let value): dte_session_set_text_field(handle, field.key, value) == 0
    case .tag(let tag, let attached): dte_session_set_tag(handle, tag, attached ? 1 : 0) == 0
    }
  }

  /// the tags in use in the library, the most used first: off the main
  /// thread
  public static func libraryTags() -> [String] {
    guard let json = dte_tags_json() else { return [] }
    defer { dte_free(json) }
    return (try? JSONDecoder().decode([String].self, from: Data(bytes: json, count: strlen(json)))) ?? []
  }
}

/// writes a photo's metadata as it changes, in order and off the main
/// thread. what could not be written stays, and is tried again with the
/// next change and at flush()
public final class MetadataWriter: @unchecked Sendable {
  private let write: @Sendable (MetadataChange) -> Bool
  private let queue = DispatchQueue(label: "darkroom.metadata", qos: .userInitiated)
  // the queue's
  private var pending: [MetadataChange] = []

  /// it keeps the session until it is gone itself
  public convenience init(session: EditSession) { self.init { session.write($0) } }

  init(_ write: @escaping @Sendable (MetadataChange) -> Bool) { self.write = write }

  /// `done`: on the queue, once it was tried
  public func set(_ change: MetadataChange, done: (@Sendable () -> Void)? = nil) {
    queue.async { [self] in
      pending.removeAll { change.replaces($0) }
      pending.append(change)
      tryPending()
      done?()
    }
  }

  /// returns once everything set was tried
  public func flush() { queue.sync { tryPending() } }

  private func tryPending() { pending = pending.filter { !write($0) } }
}
