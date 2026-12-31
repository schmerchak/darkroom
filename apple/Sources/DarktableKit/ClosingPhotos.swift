/// a photo that was left: its edit, and the texts and tags given to it
public final class LeftPhoto: @unchecked Sendable {
  // until saved. a worker's while it saves, else the main thread's
  public private(set) var session: EditSession?
  public private(set) var writer: MetadataWriter?

  public init(_ session: EditSession, writer: MetadataWriter? = nil) { (self.session, self.writer) = (session, writer) }

  /// lets the session go, which closes it, once the library has everything. a
  /// sidecar that cannot be written does not keep it
  fileprivate func save() -> Bool {
    let areTextsIn = writer?.flush() ?? true
    guard let session, session.saveToLibrary(), areTextsIn else {
      // many may have to wait for a full disk
      session?.freeCaches()
      return false
    }
    writer = nil
    self.session = nil
    return true
  }
}

/// the photos left behind, whose edits are being saved: nothing waits for them
/// but the same photo opened again, and quitting. one that the library does not
/// take is kept, and tried again with whatever asks for it, with a later save
/// that works, and by saveAgain()
@MainActor
public final class ClosingPhotos {
  /// what a save is of
  public enum Part: Hashable, Sendable { case edit(Int), texts(Int), marks }

  private var closing: [Int: (serial: Int, task: Task<Void, Never>)] = [:]
  private var serial = 0
  private var kept: [Int: LeftPhoto] = [:]
  private var failing: Set<Part> = []
  private var trying: Task<Void, Never>?

  /// the library does not take something, or has everything again
  public var onTrouble: ((_ isFailing: Bool) -> Void)?
  /// a photo that was kept is saved now
  public var onSaved: ((Int) async -> Void)?
  /// tries again what is failing and was not left: isFailing() tells
  public var saveOthers: (() async -> Void)?

  public init() {}

  /// nothing is being saved, or kept
  public var isEmpty: Bool { closing.isEmpty && kept.isEmpty }

  /// `first`: what has to end before it is saved. `saved`: not called for one
  /// that is kept
  public func add(_ photo: Int, _ left: LeftPhoto, after first: @escaping @MainActor () async -> Void = {},
                  saved: @escaping @MainActor () async -> Void = {}) {
    add(photo) { [self] in
      await first()
      let isSaved = await Self.save(left)
      kept[photo] = isSaved ? nil : left
      tried(.edit(photo), isInLibrary: isSaved)
      if isSaved { await saved() }
    }
  }

  func add(_ photo: Int, _ close: @escaping @MainActor () async -> Void) {
    serial += 1
    let mine = serial, last = closing[photo]?.task
    closing[photo] = (mine, Task {
      await last?.value
      await close()
      if closing[photo]?.serial == mine { closing[photo] = nil }
    })
  }

  private static func save(_ left: LeftPhoto) async -> Bool {
    await Task.detached(priority: .userInitiated) { left.save() }.value
  }

  /// once the photo was saved, if it is among them; one that is kept is tried
  /// again. false if the library does not have it
  @discardableResult public func closed(_ photo: Int) async -> Bool {
    while let task = closing[photo]?.task { await task.value }
    guard let left = kept[photo] else { return true }
    add(photo) { [self] in
      let isSaved = await Self.save(left)
      // it may be open again
      guard isSaved, kept[photo] === left else { return }
      kept[photo] = nil
      tried(.edit(photo), isInLibrary: true)
      await onSaved?(photo)
    }
    await closing[photo]?.task.value
    return kept[photo] == nil
  }

  /// the same of all
  @discardableResult public func closed() async -> Bool {
    while let task = closing.first?.value.task { await task.value }
    for photo in kept.keys { await closed(photo) }
    return kept.isEmpty
  }

  // MARK: what the library did not take

  /// the photo as it was left: to be opened with this, and not as the library
  /// has it. after closed()
  public func unsaved(_ photo: Int) -> LeftPhoto? { kept[photo] }
  public var unsaved: [Int] { Array(kept.keys) }

  /// it is open again, and saved with what is done from now on
  public func reopened(_ photo: Int) { kept[photo] = nil }

  public var isFailing: Bool { !failing.isEmpty }
  public func isFailing(_ part: Part) -> Bool { failing.contains(part) }

  /// what came of a save
  public func tried(_ part: Part, isInLibrary: Bool) {
    let was = isFailing
    if isInLibrary { failing.remove(part) } else { failing.insert(part) }
    if isFailing != was { onTrouble?(isFailing) }
    // the rest may go in too now
    if isInLibrary, isFailing, trying == nil { startTrying() }
  }

  public func saveAgain() async { await (trying ?? startTrying()).value }

  @discardableResult private func startTrying() -> Task<Void, Never> {
    let task = Task {
      await closed()
      await saveOthers?()
      trying = nil
    }
    trying = task
    return task
  }
}
