import Foundation
import Observation

/// edit settings copied from one photo and pasted into others, on a worker, one
/// photo after another, as one step of undo. each photo is pasted into whole or
/// not at all
@MainActor @Observable
public final class SettingsPasting {
  public struct Progress: Equatable, Sendable {
    public let isBack: Bool
    public let done: Int
    public let total: Int
  }
  public struct Trouble: Equatable, Sendable {
    public let total: Int
    public let failures: [FileFailure]
    /// modules that stayed with the photo they were copied from
    public let leftOut: [String]
  }

  /// the groups the next copy takes
  public var groups: SettingsGroups {
    didSet { groups.save(to: defaults) }
  }
  /// something was copied
  public private(set) var hasCopy = false
  /// the copy is not complete yet
  @ObservationIgnored public private(set) var isCopying = false
  /// what takes longer than about a second
  public private(set) var progress: Progress? { didSet { onProgress?(progress) } }
  @ObservationIgnored public var onProgress: ((Progress?) -> Void)?
  /// it stays until the next one
  public private(set) var trouble: Trouble? { didSet { onTrouble?(trouble) } }
  @ObservationIgnored public var onTrouble: ((Trouble?) -> Void)?
  public var isRunning: Bool { line.isRunning }

  /// the window's
  @ObservationIgnored public weak var undoManager: UndoManager?
  /// a photo that is open in the window
  @ObservationIgnored public var open: ((Int) -> (any OpenEdit)?)?
  /// what has to be over before a photo's edit is changed: one being saved,
  /// or the photo being opened. false if the library did not take it
  @ObservationIgnored public var prepare: ((Int) async -> Bool)?
  /// the edit of such a photo
  @ObservationIgnored public var unsaved: ((Int) -> EditSession?)?
  /// a photo has another edit
  @ObservationIgnored public var onChange: ((Int) async -> Void)?
  /// undo, or redo, was asked for of these
  @ObservationIgnored public var onReturning: (([Int]) -> Void)?

  @ObservationIgnored var writeSidecar = AlbumStore().writeSidecar

  private typealias Copy = (edit: CopiedEdit, leftOut: [String])
  @ObservationIgnored private var copy: (photo: Int, task: Task<Copy?, Never>, groups: SettingsGroups)?

  private final class Step {
    let photos: [Int]
    let names: [Int: String]
    /// the edit each photo has not now: the one before while it is pasted
    /// into, the pasted one once that is undone
    var kept: [Int: Int32] = [:]
    var pasted: Set<Int> = []
    /// the same of the open photo, until it is left: undo and redo of its own
    /// steps before and after this one do not wait for the library
    var place: (photo: Int, edit: any OpenEdit, place: EditPlace)?
    /// undos and redos under way or waiting
    var returning = 0
    let isStopped = Flag()
    init(_ photos: [Int], _ names: [Int: String]) { (self.photos, self.names) = (photos, names) }
  }
  /// the undo manager does not keep them
  @ObservationIgnored private var steps: [Step] = []
  @ObservationIgnored private let line = SerialWork()
  @ObservationIgnored private var running: Step?
  /// open photos with work under way or waiting: they are not to close yet
  @ObservationIgnored private var held: [Int: (count: Int, edit: any OpenEdit)] = [:]
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let patience: Duration
  private static let queue = DispatchQueue(label: "settings-pasting", qos: .userInitiated)

  public init(defaults: UserDefaults = .standard, patience: Duration = .seconds(1)) {
    (self.defaults, self.patience) = (defaults, patience)
    groups = SettingsGroups.load(from: defaults)
  }

  /// the photo's edit as it is now, whatever becomes of it later. `opened`: its
  /// session, if it is open
  public func copy(_ photo: Int, _ opened: EditSession?) {
    let groups = groups
    guard !groups.isEmpty else { return }
    // now, in line with the changes made so far
    let taken = opened.flatMap(CopiedEdit.init)
    let task = Task { () -> Copy? in
      var taken = taken
      if taken == nil, await prepare?(photo) == false {
        taken = unsaved?(photo).flatMap(CopiedEdit.init)
        guard taken != nil else { return nil }
      }
      return await Self.queue.run { [taken] in
        guard let edit = taken ?? CopiedEdit(photo: photo), edit.ready() else { return nil }
        return (edit, edit.leftOut(of: groups))
      }
    }
    copy = (photo, task, groups)
    hasCopy = true
    trouble = nil
    isCopying = true
    Task {
      _ = await task.value
      if copy?.task == task { isCopying = false }
    }
  }

  /// into the photos by their ids, the current one first. not into the one it
  /// was copied from
  public func paste(into photos: [Int], names: [Int: String]) {
    guard let copy else { return }
    let photos = photos.filter { $0 != copy.photo }
    guard !photos.isEmpty else { return }
    let step = Step(photos, names)
    steps.append(step)
    register(step) { $0.takeBack(step) }
    trouble = nil
    enqueue(step) { [self] in
      guard let copied = await copy.task.value else {
        trouble = Trouble(total: 1, failures: [FileFailure(path: "", reason: "The copied photo could not be read.")], leftOut: [])
        return drop(step)
      }
      let edit = copied.edit, groups = copy.groups
      let failures = await work(step, photos, isBack: nil) { await self.paste(edit, groups, into: $0, step) }
      if !failures.isEmpty || !copied.leftOut.isEmpty {
        trouble = Trouble(total: photos.count, failures: failures, leftOut: copied.leftOut)
      }
      progress = nil
      if step.kept.isEmpty { drop(step) }
    }
  }

  /// it did nothing, and undo would do nothing
  private func drop(_ step: Step) {
    undoManager?.forget(step)
    steps.removeAll { $0 === step }
  }

  private func takeBack(_ step: Step) {
    step.isStopped.value = true
    exchange(step, isBack: true)
  }

  private func exchange(_ step: Step, isBack: Bool) {
    register(step) { isBack ? $0.exchange(step, isBack: false) : $0.takeBack(step) }
    trouble = nil
    onReturning?(step.photos)
    // at once, in line with the photo's own steps
    var from: (photo: Int, checkpoint: EditSession.Checkpoint)?
    if let last = step.place {
      let there = last.edit.go(to: last.place)
      step.place = (last.photo, last.edit, there)
      from = (last.photo, there.checkpoint)
      hold(last.photo, last.edit)
    }
    step.returning += 1
    enqueue(step) { [self, from] in
      defer { step.returning -= 1 }
      let kept = step.kept
      let photos = step.photos.filter { kept[$0] != nil && step.pasted.contains($0) == isBack }
      let failures = await work(step, photos, isBack: isBack) { photo in
        if let from, from.photo == photo { return await Self.queue.run { EditPaste.exchange(kept[photo] ?? 0, from: from.checkpoint) } }
        return await self.putBack(kept[photo] ?? 0, to: photo, step)
      }
      if let from { release(from.photo) }
      if !failures.isEmpty { trouble = Trouble(total: photos.count, failures: failures, leftOut: []) }
      progress = nil
    }
  }

  // MARK: one photo

  /// its open edit, once nothing else is under way with it. one that is held is
  /// not closed before this
  private func opened(_ photo: Int) async throws(NotOpened) -> (any OpenEdit)? {
    if let held = held[photo] { return held.edit }
    let isSaved = await prepare?(photo) ?? true
    guard let edit = held[photo]?.edit ?? open?(photo) else {
      if !isSaved { throw .notSaved }
      return nil
    }
    return edit
  }

  private enum NotOpened: Error { case notSaved }

  private func hold(_ photo: Int, _ edit: any OpenEdit) { held[photo] = ((held[photo]?.count ?? 0) + 1, edit) }

  private func release(_ photo: Int) {
    guard let (count, edit) = held[photo] else { return }
    held[photo] = count > 1 ? (count - 1, edit) : nil
  }

  private func paste(_ copied: CopiedEdit, _ groups: SettingsGroups, into photo: Int, _ step: Step) async -> EditPaste.Result {
    let opened: (any OpenEdit)?
    do { opened = try await self.opened(photo) } catch { return (.notSaved, 0) }
    guard let edit = opened else {
      return await Self.queue.run { autoreleasepool { EditPaste.paste(copied, groups, into: photo) } }
    }
    hold(photo, edit)
    defer { release(photo) }
    let session = edit.session
    let prepared = await Self.queue.run { EditPaste.Prepared(copied, groups, into: session) }
    var before: EditPlace?
    if !step.isStopped.value, open?(photo) === edit {
      before = session.batch {
        let before = edit.place()
        prepared.queue()
        return before
      }
      step.place = before.map { (photo, edit, $0) }
    }
    let checkpoint = before?.checkpoint
    let result = await Self.queue.run { prepared.finish(before: checkpoint) }
    if !result.outcome.isDone { step.place = nil }
    return step.isStopped.value && before == nil ? (.unchanged, 0) : result
  }

  private func putBack(_ kept: Int32, to photo: Int, _ step: Step) async -> EditPaste.Result {
    let opened: (any OpenEdit)?
    do { opened = try await self.opened(photo) } catch { return (.notSaved, 0) }
    guard let edit = opened else {
      return await Self.queue.run { autoreleasepool { EditPaste.putBack(kept, to: photo, nil) } }
    }
    // it was opened again since: from here on it goes as above
    hold(photo, edit)
    defer { release(photo) }
    let session = edit.session, place = open?(photo) === edit ? edit.place() : nil
    let result = await Self.queue.run { EditPaste.putBack(kept, to: photo, session) }
    // not if the next one was asked for: that goes the way this one did
    if result.outcome.isDone, let place, open?(photo) === edit, step.returning == 1 { step.place = (photo, edit, place) }
    return result
  }

  /// the open photo is left: no step keeps it open
  public func left(_ photo: Int) {
    for step in steps where step.place?.photo == photo { step.place = nil }
  }

  /// before a photo that was left is closed
  public func settled(_ photo: Int) async {
    while held[photo] != nil { try? await Task.sleep(for: .milliseconds(5)) }
  }

  private func register(_ step: Step, _ back: @escaping @MainActor (SettingsPasting) -> Void) {
    undoManager?.registerStep("Paste Edit Settings".undoing(step.photos.count), with: step) { [weak self] _ in
      if let self { back(self) }
    }
  }

  private func enqueue(_ step: Step, _ run: @escaping @MainActor () async -> Void) {
    line.add { [self] in
      running = step
      await run()
      running = nil
    }
  }

  /// `isBack` nil: they are pasted into, which can be stopped. undo and redo
  /// are not: half done, nothing would tell which half
  private func work(_ step: Step, _ photos: [Int], isBack: Bool?,
                    _ one: @MainActor (Int) async -> EditPaste.Result) async -> [FileFailure] {
    let start = ContinuousClock.now
    var reasons: [Int: String] = [:], behind: [Int] = []
    for (i, photo) in photos.enumerated() {
      if isBack == nil, step.isStopped.value { break }
      if .now - start > patience { progress = Progress(isBack: isBack == true, done: i, total: photos.count) }
      var result: EditPaste.Result = (.inUse, 0)
      // it may be on its way into the window, or out of it
      for attempt in 0..<20 where result.outcome == .inUse {
        if attempt > 0 { try? await Task.sleep(for: .milliseconds(100)) }
        result = await one(photo)
      }
      if result.outcome.isDone {
        step.kept[photo] = result.kept
        if isBack == true { step.pasted.remove(photo) } else { step.pasted.insert(photo) }
        await onChange?(photo)
      }
      reasons[photo] = result.outcome.reason
      if result.outcome == .noSidecar { behind.append(photo) }
    }
    // the library has it: only the sidecars are tried again
    for pause in PhotoAlbums.saveAgainAfter where !behind.isEmpty {
      try? await Task.sleep(for: pause)
      let write = writeSidecar, some = behind
      behind = await Self.queue.run { some.filter { photo in !autoreleasepool { write(photo) } } }
      for photo in some where !behind.contains(photo) { reasons[photo] = nil }
    }
    return photos.compactMap { photo in reasons[photo].map { FileFailure(path: step.names[photo] ?? "", reason: $0) } }
  }

  /// what is pasted by now stays, and undo takes it back
  public func stop() { running?.isStopped.value = true }

  public func finished() async { await line.finished() }
}

extension SettingsPasting.Progress {
  /// "Pasting into 12 of 300…"
  public var summary: String {
    "\(isBack ? "Undoing" : "Pasting into") \((done + 1).formatted()) of \(total.formatted())…"
  }
}

extension SettingsPasting.Trouble {
  /// a photo is without the settings. not if only a sidecar is
  public var hasUnpasted: Bool { failures.contains { $0.reason != PasteOutcome.noSidecar.reason } }

  public var summary: String {
    var parts: [String] = []
    if failures.count == 1, let one = failures.first {
      parts.append(one.name.isEmpty ? one.reason : "“\(one.name)”: \(one.reason)")
    } else if !failures.isEmpty {
      parts.append("There were problems with \(failures.count.formatted()) of \(total.photos).")
    }
    if !leftOut.isEmpty {
      parts.append("Not pasted, as it is drawn on the copied photo: \(leftOut.map(\.localizedCapitalized).formatted()).")
    }
    return parts.joined(separator: " ")
  }
}
