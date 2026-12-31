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

  /// a dot, for Differentiate Without Color with the color's first letter in it
  public func symbol(isLettered: Bool) -> String { isLettered ? "\(title.prefix(1).lowercased()).circle.fill" : "circle.fill" }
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
    self.stars = stars.held(to: Self.ratings)
    if flag == .reject { flag = .none }
  }

  public mutating func set(_ flag: PhotoFlag) { self.flag = flag }

  /// the one shown, the first of several. set, it is the only one
  public var label: ColorLabel? {
    get { labels.min { $0.rawValue < $1.rawValue } }
    set { labels = newValue.map { [$0] } ?? [] }
  }

  /// what a change was about, as it is in `other`; the rest stays. stars given
  /// may have cleared a reject
  mutating func take(_ what: CurrentMarks.Badge.Content, from other: PhotoMarks) {
    switch what {
    case .stars: (stars, flag) = (other.stars, other.flag)
    case .flag: flag = other.flag
    case .label: labels = other.labels
    }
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
  func write(image: Int) -> Bool { result(ofWriting: image) == 0 }

  fileprivate func result(ofWriting image: Int) -> Int32 {
    var m = dte_marks(stars: Int32(stars), flag: Int32(flag.rawValue),
                      labels: labels.reduce(0) { $0 | 1 << Int32($1.rawValue) })
    return dte_image_set_marks(Int32(image), &m)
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

extension [MarksChange] {
  fileprivate func marks(of image: Int) -> PhotoMarks? { first { $0.image == image }?.marks }
}

/// the marks of the photo in the window, as the bottom bar and the menus
/// show and change them. each change shows at once, and is written off the
/// main thread, by the photo's id: whether it is still open by then does not
/// matter. it is a step of undo that stays when the photo is left: undo and
/// redo go back to the photo it was given to
@MainActor @Observable
public final class CurrentMarks {
  public private(set) var marks = PhotoMarks()
  /// the photo's id in the library; nil without one
  public private(set) var image: Int?
  /// what a change is told by over the photo where the bar is hidden
  public private(set) var badge: Badge?
  /// the bar is out of sight, and a change has to be told
  @ObservationIgnored public var tellsChanges = false
  /// photos' marks are others: given here, or read from the library
  @ObservationIgnored public var onChange: (([Int: PhotoMarks]) -> Void)?
  /// the photos selected beside `image`, which a change is for too
  @ObservationIgnored public var others: Set<Int> = [] {
    didSet { if others != oldValue { tellSelected() } }
  }
  /// the marks one of those has, as the list shows them
  @ObservationIgnored public var listed: ((Int) -> PhotoMarks?)?
  /// the window's
  @ObservationIgnored public weak var undoManager: UndoManager?
  /// undo or redo is about to change a photo that is not in the window: brings
  /// it there
  @ObservationIgnored public var goTo: ((Int) -> Void)?
  /// the same of a change given to several at once
  @ObservationIgnored public var goToAll: (([Int]) -> Void)?
  @ObservationIgnored private let writer: LibraryWriter<MarksChange>
  @ObservationIgnored private let read: @Sendable (Int) -> PhotoMarks?
  /// photos whose marks are being read, and what was changed meanwhile
  @ObservationIgnored private var reading: [Int: [Step]] = [:]
  /// of the photos shown so far, as they were last
  @ObservationIgnored private var known: [Int: PhotoMarks] = [:]

  /// one change of a photo's marks
  private final class Step {
    let image: Int
    let name: String
    let told: Badge.Content
    private let change: (inout PhotoMarks) -> Void
    /// what it changed. of one made before the library was read, what showed
    /// then, until apply(to:) runs again on what was read
    private(set) var before = PhotoMarks()

    init(_ image: Int, _ name: String, _ told: Badge.Content, _ change: @escaping (inout PhotoMarks) -> Void) {
      (self.image, self.name, self.told, self.change) = (image, name, told, change)
    }

    func apply(to marks: inout PhotoMarks) {
      before = marks
      change(&marks)
    }

    /// `before` is asked for as late as it is needed
    var back: Step {
      let told: Badge.Content = switch told {
      case .stars: .stars(before.stars)
      case .flag: .flag(before.flag)
      case .label: .label(before.label)
      }
      return Step(image, name, told) { $0.take(told, from: self.before) }
    }
  }

  public struct Badge: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
      case stars(Int), flag(PhotoFlag), label(ColorLabel?)
    }
    /// nil: nothing was given, and it tells how many a key will mark
    public let content: Content?
    /// how many it is about
    public let photos: Int
    /// tells one from the next with the same content
    public let serial: Int
  }

  public convenience init() {
    self.init(writer: LibraryWriter { LibraryWrite($0.marks.result(ofWriting: $0.image)) })
  }

  init(writer: LibraryWriter<MarksChange>, read: @escaping @Sendable (Int) -> PhotoMarks? = { PhotoMarks.read(image: $0) }) {
    (self.writer, self.read) = (writer, read)
  }

  /// another photo is in the window, or none
  public func show(_ marks: PhotoMarks, of image: Int?) {
    self.image = image
    others = []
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
      for step in early { step.apply(to: &marks) }
      return
    }
    reading[image] = []
    writer.after { [read] unwritten in
      let found = unwritten.marks(of: image) ?? read(image)
      Task { @MainActor in self.found(found, of: image) }
    }
  }

  private func found(_ found: PhotoMarks?, of image: Int) {
    guard let early = reading.removeValue(forKey: image) else { return }
    // no such photo any more
    guard let found else {
      known[image] = nil
      if self.image == image { show(PhotoMarks(), of: nil) }
      return
    }
    // as it was told so far
    var told = known[image] ?? found
    for step in early { step.apply(to: &told) }
    var marks = found
    for step in early { step.apply(to: &marks) }
    known[image] = marks
    if self.image == image, self.marks != marks { self.marks = marks }
    if marks != told { onChange?([image: marks]) }
    if marks != found { writer.set(MarksChange(image: image, marks: marks)) }
  }

  /// `only`: another photo's marks, whatever is selected. the same of the others
  public func rate(_ stars: Int, only: Int? = nil) {
    change("Rating", .stars(stars), only) { $0.rate(stars) }
  }

  public func click(star: Int) {
    var to = marks
    to.click(star: star)
    rate(to.stars)
  }

  /// what a click on a flag's button gives: on the one the photo has, none
  public func clicked(_ flag: PhotoFlag) -> PhotoFlag { marks.flag == flag ? .none : flag }

  public func set(_ flag: PhotoFlag, only: Int? = nil) {
    change(flag.title, .flag(flag), only) { $0.set(flag) }
  }

  /// a flag's key, or its button. with auto-advance a pick or a reject goes on
  /// to the next photo, one the photo has already too. `next` is asked first:
  /// the flag may take the photo off the list. the last photo stays
  public func cull(_ flag: PhotoFlag, advance: Bool, next: () -> LibraryPhoto?, open: (LibraryPhoto) -> Void) {
    let next = advance && flag != .none ? next() : nil
    set(flag)
    guard let next else { return }
    // over the next one it tells of this one
    let told = badge
    open(next)
    badge = told
  }

  public func set(_ label: ColorLabel?, only: Int? = nil) {
    change("Color Label", .label(label), only) { $0.label = label }
  }

  /// the badge was seen
  public func dismiss(_ badge: Badge) {
    if self.badge == badge { self.badge = nil }
  }

  /// returns once everything was tried: false if the library did not take it
  public func flush() -> Bool {
    if reading.contains(where: { !$0.value.isEmpty }) { writer.flush() }
    for (image, early) in reading where !early.isEmpty { found(writer.unwritten.marks(of: image) ?? read(image), of: image) }
    return writer.flush()
  }

  /// each time something was tried, whether the library has all marks
  public func tell(_ onTried: @escaping @MainActor (Bool) -> Void) { writer.tell(onTried) }

  /// a photo's marks that the library did not take
  public func unwritten(of image: Int) async -> PhotoMarks? {
    await Task.detached { [writer] in writer.unwritten.marks(of: image) }.value
  }

  /// the same off the main thread: before a photo is opened, whose sidecar
  /// is read again
  /// `true` if the library has them all
  @discardableResult public func flushed() async -> Bool {
    await onceRead { [writer] in await Task.detached { writer.flush() }.value }
  }

  /// once everything given so far was tried: `true` if the library has it all.
  /// unlike flushed() it does not try again what could not be written
  public func tried() async -> Bool { await onceRead { [writer] in await writer.tried() } }

  /// what was changed while its photo's marks were read is given to the writer
  /// only then: an answer from before that says nothing of it
  private func onceRead(_ ask: () async -> Bool) async -> Bool {
    while true {
      let wasReading = !reading.isEmpty, isInLibrary = await ask()
      if !wasReading, reading.isEmpty { return isInLibrary }
    }
  }

  /// something given is still on its way to the library
  public var isWriting: Bool { writer.isWriting || reading.contains { !$0.value.isEmpty } }

  /// over the photo alone nothing else says that a key marks several
  public func tellSelected() {
    let count = others.union(image.map { [$0] } ?? []).count
    if image != nil, count > 1 { tell(nil, of: count) }
  }

  private func change(_ name: String, _ told: Badge.Content, _ only: Int?, _ change: @escaping (inout PhotoMarks) -> Void) {
    guard let first = only ?? image else { return }
    let photos = only.map { [$0] } ?? [first] + others.subtracting([first]).sorted()
    if photos == [image] { make(Step(first, name, told, change)) } else { make(photos.map { Step($0, name, told, change) }) }
  }

  /// of several photos, as one step of undo
  private func make(_ steps: [Step]) {
    var made: [Step] = [], changed: [Int: PhotoMarks] = [:], toWrite: [MarksChange] = []
    for step in steps {
      let photo = step.image
      if let first = steps.first, photo == first.image { tell(step.told, of: steps.count) }
      let was = photo == image ? marks : reading[photo] != nil ? known[photo] ?? PhotoMarks() : listed?(photo) ?? known[photo] ?? PhotoMarks()
      var to = was
      step.apply(to: &to)
      guard to != was || undoManager?.isUndoing == true || undoManager?.isRedoing == true else { continue }
      made.append(step)
      guard to != was else { continue }
      changed[photo] = to
      known[photo] = to
      if photo == image { marks = to }
      if reading[photo] != nil { reading[photo]!.append(step) } else { toWrite.append(MarksChange(image: photo, marks: to)) }
    }
    guard !made.isEmpty else { return }
    if !toWrite.isEmpty { writer.set(toWrite) }
    if !changed.isEmpty { onChange?(changed) }
    undoManager?.registerStep(made[0].name.undoing(made.count), with: self) { target in
      target.goToAll?(made.map(\.image))
      target.make(made.map(\.back))
    }
  }

  private func tell(_ content: Badge.Content?, of photos: Int = 1) {
    if tellsChanges { badge = Badge(content: content, photos: photos, serial: (badge?.serial ?? 0) + 1) }
  }

  /// the photo in the window's
  private func make(_ step: Step) {
    // told also of a photo that has it: the key did something
    tell(step.told)
    var to = marks
    step.apply(to: &to)
    let isReading = reading[step.image] != nil
    if isReading { reading[step.image]!.append(step) }
    if to != marks {
      marks = to
      onChange?([step.image: to])
      if !isReading {
        known[step.image] = to
        writer.set(MarksChange(image: step.image, marks: to))
      }
    } else if undoManager?.isUndoing != true, undoManager?.isRedoing != true {
      return
    }
    undoManager?.registerStep(step.name, with: self) { target in
      if target.image != step.image { target.goTo?(step.image) }
      // it may be gone from the library
      if target.image == step.image { target.make(step.back) }
    }
  }
}
