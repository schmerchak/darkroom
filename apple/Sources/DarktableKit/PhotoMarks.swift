import CDTEngine
import Foundation
import Observation

/// picked or rejected, or neither
public enum PhotoFlag: Int, Sendable {
  case none, pick, reject

  /// the command that sets it, and the undo step's name
  public var title: String {
    switch self {
    case .none: "Unflag"
    case .pick: "Pick"
    case .reject: "Reject"
    }
  }

  /// what a photo with it is
  public var state: String {
    switch self {
    case .none: "Unflagged"
    case .pick: "Picked"
    case .reject: "Rejected"
    }
  }

  /// its plain key: Z and X lie beside each other, and U is Lightroom's
  public var key: Character {
    switch self {
    case .none: "u"
    case .pick: "z"
    case .reject: "x"
    }
  }
}

/// darktable's color labels, in its order
public enum ColorLabel: Int, CaseIterable, Sendable {
  case red, yellow, green, blue, purple

  public var title: String {
    switch self {
    case .red: "Red"
    case .yellow: "Yellow"
    case .green: "Green"
    case .blue: "Blue"
    case .purple: "Purple"
    }
  }
}

/// what a photo is given while culling. darktable's rules (common/ratings.c):
/// a rejected photo keeps its stars, and stars given to it, or taken away,
/// clear the reject. a pick and a reject exclude each other
public struct PhotoMarks: Equatable, Sendable {
  public static let ratings = 0...5

  public private(set) var stars = 0
  public private(set) var flag = PhotoFlag.none
  /// darktable can give a photo several
  private(set) var labels: Set<ColorLabel> = []

  public init() {}

  init(stars: Int, flag: PhotoFlag, labels: Set<ColorLabel>) {
    (self.stars, self.flag, self.labels) = (stars, flag, labels)
  }

  public mutating func rate(_ stars: Int) {
    self.stars = min(max(stars, Self.ratings.lowerBound), Self.ratings.upperBound)
    if flag == .reject { flag = .none }
  }

  public mutating func set(_ flag: PhotoFlag) { self.flag = flag }

  /// the one shown, the first of several. set, it is the only one
  public var label: ColorLabel? {
    get { labels.min { $0.rawValue < $1.rawValue } }
    set { labels = newValue.map { [$0] } ?? [] }
  }

  /// a click on a star: that many, or none if it was that many
  public mutating func click(star: Int) { rate(star == stars && flag != .reject ? 0 : star) }

  /// what the library says of a photo, nil for none. it waits for a write to
  /// the library: off the main thread
  public static func read(image: Int) -> PhotoMarks? {
    var m = dte_marks()
    guard dte_image_marks(Int32(image), &m) != 0 else { return nil }
    return PhotoMarks(m)
  }

  init(_ m: dte_marks) {
    self.init(stars: Int(m.stars), flag: PhotoFlag(rawValue: Int(m.flag)) ?? .none,
              labels: Set(ColorLabel.allCases.filter { m.labels & (1 << $0.rawValue) != 0 }))
  }

  /// to the library and the sidecar: off the main thread. false if either
  /// could not be written
  func write(image: Int) -> Bool {
    var m = dte_marks(stars: Int32(stars), flag: Int32(flag.rawValue),
                      labels: labels.reduce(0) { $0 | 1 << Int32($1.rawValue) })
    return dte_image_set_marks(Int32(image), &m) == 0
  }
}

extension EditSession {
  /// the library's id of the photo
  public var libraryID: Int { Int(dte_session_image_id(handle)) }
}

/// a photo's marks set
struct MarksChange: Equatable, LibraryChange {
  let image: Int
  let marks: PhotoMarks

  func replaces(_ other: MarksChange) -> Bool { image == other.image }
}

/// the marks of the photo in the window, as the bottom bar and the menus
/// show and change them. each change shows at once, is a step of undo, and
/// is written off the main thread, by the photo's id: whether it is still
/// open by then does not matter
@MainActor @Observable
public final class CurrentMarks {
  public private(set) var marks = PhotoMarks()
  /// the photo's id in the library; nil without one
  public private(set) var image: Int?
  /// what a change is told by over the photo where the bar is hidden
  public private(set) var badge: Badge?
  /// the bar is out of sight, and a change has to be told
  @ObservationIgnored public var tellsChanges = false
  /// a photo's marks are others: given here, or read from the library
  @ObservationIgnored public var onChange: ((PhotoMarks, Int) -> Void)?
  /// the window's
  @ObservationIgnored public weak var undoManager: UndoManager?
  @ObservationIgnored private let writer: LibraryWriter<MarksChange>
  @ObservationIgnored private let read: @Sendable (Int) -> PhotoMarks?
  /// photos whose marks are being read, and what was changed meanwhile
  @ObservationIgnored private var reading: [Int: [Early]] = [:]
  /// of the photos shown so far, as they were last
  @ObservationIgnored private var known: [Int: PhotoMarks] = [:]

  private struct Early {
    let name: String
    let told: Badge.Content
    let change: (inout PhotoMarks) -> Void
  }

  public struct Badge: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
      case stars(Int), flag(PhotoFlag), label(ColorLabel?)
    }
    public let content: Content
    /// tells one from the next with the same content
    public let serial: Int
  }

  public convenience init() { self.init(writer: LibraryWriter { $0.marks.write(image: $0.image) }) }

  init(writer: LibraryWriter<MarksChange>, read: @escaping @Sendable (Int) -> PhotoMarks? = { PhotoMarks.read(image: $0) }) {
    (self.writer, self.read) = (writer, read)
  }

  /// another photo is in the window, or none
  public func show(_ marks: PhotoMarks, of image: Int?) {
    undoManager?.removeAllActions(withTarget: self)
    self.image = image
    self.marks = marks
    if let image { known[image] = marks }
    badge = nil
  }

  /// a photo of the library is in the window. its marks are read off the main
  /// thread, once those given before are written: `expected` shows until then,
  /// a list's. what is changed meanwhile shows too, and is written to the
  /// marks the library has, whichever photo is in the window by then
  public func show(_ image: Int, expected: PhotoMarks) {
    show(known[image] ?? expected, of: image)
    if let early = reading[image] {
      for e in early { e.change(&marks) }
      return
    }
    reading[image] = []
    writer.after { [read] in
      let found = read(image)
      Task { @MainActor in self.found(found, of: image) }
    }
  }

  private func found(_ found: PhotoMarks?, of image: Int) {
    guard let early = reading.removeValue(forKey: image) else { return }
    guard self.image == image else {
      write(early, to: found, of: image)
      return
    }
    // no such photo any more
    guard let found else { return show(PhotoMarks(), of: nil) }
    var marks = found
    if known[image] != found { onChange?(found, image) }
    known[image] = found
    if early.isEmpty { return self.marks = found }
    for e in early {
      let from = marks
      e.change(&marks)
      if marks != from { go(from: from, to: marks, e.name, e.told) }
    }
    if self.marks != marks { self.marks = marks }
  }

  private func write(_ early: [Early], to found: PhotoMarks?, of image: Int) {
    guard let found else { return }
    var marks = found
    for e in early { e.change(&marks) }
    known[image] = marks
    onChange?(marks, image)
    if marks != found { writer.set(MarksChange(image: image, marks: marks)) }
  }

  public func rate(_ stars: Int) {
    change("Rating", .stars(stars)) { $0.rate(stars) }
  }

  public func click(star: Int) {
    var to = marks
    to.click(star: star)
    rate(to.stars)
  }

  /// a flag's button: a click on the one the photo has takes it off
  public func click(flag: PhotoFlag) { set(marks.flag == flag ? PhotoFlag.none : flag) }

  public func set(_ flag: PhotoFlag) {
    change(flag.title, .flag(flag)) { $0.set(flag) }
  }

  public func set(_ label: ColorLabel?) {
    change("Color Label", .label(label)) { $0.label = label }
  }

  /// the badge was seen
  public func dismiss(_ badge: Badge) {
    if self.badge == badge { self.badge = nil }
  }

  /// returns once everything is written
  public func flush() {
    if reading.contains(where: { !$0.value.isEmpty }) { writer.flush() }
    for (image, early) in reading where !early.isEmpty {
      reading[image] = nil
      write(early, to: read(image), of: image)
    }
    writer.flush()
  }

  /// the same off the main thread: before a photo is opened, whose sidecar
  /// is read again
  public func flushed() async {
    let writer = writer
    repeat { await Task.detached { writer.flush() }.value } while !reading.isEmpty
  }

  private func change(_ name: String, _ told: Badge.Content, _ change: @escaping (inout PhotoMarks) -> Void) {
    guard let image else { return }
    // told also of a photo that has it: the key did something
    tell(told)
    var to = marks
    change(&to)
    if reading[image] != nil {
      reading[image]!.append(Early(name: name, told: told, change: change))
      marks = to
      onChange?(to, image)
    } else if to != marks {
      go(from: marks, to: to, name, told)
    }
  }

  private func tell(_ content: Badge.Content) {
    if tellsChanges { badge = Badge(content: content, serial: (badge?.serial ?? 0) + 1) }
  }

  private func go(from: PhotoMarks, to: PhotoMarks, _ name: String, _ told: Badge.Content) {
    guard let image else { return }
    marks = to
    known[image] = to
    onChange?(to, image)
    writer.set(MarksChange(image: image, marks: to))
    guard let undoManager else { return }
    // as EditUndo's steps
    let group = !undoManager.groupsByEvent && !undoManager.isUndoing && !undoManager.isRedoing
    if group { undoManager.beginUndoGrouping() }
    undoManager.registerUndo(withTarget: self) { target in
      MainActor.assumeIsolated {
        let back: Badge.Content = switch told {
        case .stars: .stars(from.stars)
        case .flag: .flag(from.flag)
        case .label: .label(from.label)
        }
        target.tell(back)
        target.go(from: to, to: from, name, back)
      }
    }
    undoManager.setActionName(name)
    if group { undoManager.endUndoGrouping() }
  }
}
