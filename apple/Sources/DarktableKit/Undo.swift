import Foundation

/// undo and redo of an edit, through a window's UndoManager: Edit > Undo
/// and Redo, ⌘Z and ⇧⌘Z, with each step named for what it did.
///
/// each step is one user action: an edit(_:_:) call (a menu pick, a
/// toggle, a typed value, a reset, a module switched on with what comes
/// with it), or every edit between beginGesture() and endGesture() (a
/// slider drag). a step keeps the edit as it was before it twice over: an
/// engine checkpoint, which restores darktable's history itself, and the
/// app's own `State`, the values its controls show. undo restores both at
/// once, and only queues: it never waits for a render
@MainActor
public final class EditUndo<State>: OpenEdit {
  /// the window's; nil records nothing
  public weak var undoManager: UndoManager?
  public let session: EditSession
  private let capture: () -> State
  private let apply: (State) -> Void
  /// the same for a step of several photos (go(to:)); nil: as any other
  public var applyPlace: ((State) -> Void)?

  fileprivate struct Step {
    let checkpoint: EditSession.Checkpoint
    let state: State
  }

  /// a drag under way: the step before it, and its name once an edit
  /// changed something
  private var gesture: (before: Step, name: String?)?

  /// what a modal task's steps are registered with, so that they can be
  /// taken off the stacks together when it ends
  private final class Owner {}

  /// a modal task under way (crop mode): the edit as it began, the owner
  /// of its steps, how many of them are on the undo stack, and whether it
  /// changed anything at all
  private var task: (before: Step, owner: Owner, depth: Int, touched: Bool)?

  /// `capture` returns what the controls show now; `apply` shows a
  /// captured state again
  public init(session: EditSession, capture: @escaping () -> State, apply: @escaping (State) -> Void) {
    self.session = session
    self.capture = capture
    self.apply = apply
  }

  /// the edit as it stands, in the engine's queue and on screen
  private func now() -> Step {
    Step(checkpoint: session.checkpoint(), state: capture())
  }

  /// one edit, undone as one step named `name` if `body` returns true,
  /// which it does when it changed something. `body` queues the edit; the
  /// checkpoint is queued ahead of it, in the same batch. inside a
  /// gesture it joins the gesture's step. returns what `body` did
  @discardableResult
  public func edit(_ name: String, _ body: () -> Bool) -> Bool {
    if gesture != nil {
      // still one batch: a curve's node added mid-drag moves the nodes
      // after it, and a pass must not render them half moved
      let changed = session.batch(body)
      if changed, gesture?.name == nil { gesture?.name = name }
      if changed { task?.touched = true }
      return changed
    }
    let (before, changed) = session.batch { (now(), body()) }
    if changed { register(before, name, owner) }
    return changed
  }

  /// the edit as it was before a change whose result is read back later
  public struct Pending {
    fileprivate let before: Step
  }

  /// a change the app shows only once the engine has applied it, as an
  /// instance made or removed: `body` queues it, after a checkpoint, in one
  /// batch. nil if `body` returns false, having queued nothing. once the
  /// app shows the result, commit(_:_:) makes it one step
  public func prepare(_ body: () -> Bool) -> Pending? {
    endGesture()
    let (before, queued) = session.batch { (now(), body()) }
    return queued ? Pending(before: before) : nil
  }

  /// register a prepared change as one step named `name`
  public func commit(_ pending: Pending, _ name: String) {
    register(pending.before, name, owner)
  }

  /// a drag starts: what it changes until endGesture() is one step
  public func beginGesture() {
    endGesture()
    gesture = (now(), nil)
  }

  /// the drag ended. a drag that changed nothing is no step
  public func endGesture() {
    guard let gesture else { return }
    self.gesture = nil
    if let name = gesture.name { register(gesture.before, name, owner) }
  }

  /// take back what the gesture changed, as if it had not happened: the
  /// edit and its history return to where the gesture began, and no step
  /// is left (a double-click that removes the point its first click added)
  public func cancelGesture() {
    guard let gesture else { return }
    self.gesture = nil
    guard gesture.name != nil else { return }
    session.restore(gesture.before.checkpoint)
    apply(gesture.before.state)
  }

  /// a modal task starts: until endTask(_:) or cancelTask(), each of its
  /// edits is a step of its own, which undo and redo step through as any
  /// other; once it ends, they are one step. as darktable's crop: one
  /// session, one history item (crop.c:697-703)
  public func beginTask() {
    endGesture()
    task = (now(), Owner(), 0, false)
  }

  public var inTask: Bool { task != nil }

  /// the edit as it was when the task under way began: what a save writes
  /// meanwhile, as the task may yet be canceled
  public var taskStart: EditSession.Checkpoint? { task?.before.checkpoint }

  /// the task is done: its changes still in effect become one step named
  /// `name`, and none if it has none left
  public func endTask(_ name: String) {
    endGesture()
    guard let task else { return }
    self.task = nil
    undoManager?.removeAllActions(withTarget: task.owner)
    if task.depth > 0 { register(task.before, name, self) }
  }

  /// take back everything the task changed: the edit and its history
  /// return to where it began, and none of its steps is left
  public func cancelTask() {
    gesture = nil
    guard let task else { return }
    self.task = nil
    undoManager?.removeAllActions(withTarget: task.owner)
    guard task.touched else { return }
    session.restore(task.before.checkpoint)
    apply(task.before.state)
  }

  /// the photo is left: its steps go, and those of others stay
  public func forget() {
    gesture = nil
    if let task { undoManager?.forget(task.owner) }
    task = nil
    undoManager?.forget(self)
  }

  public func place() -> EditPlace {
    endGesture()
    let now = now()
    return EditPlace(checkpoint: now.checkpoint, state: now.state)
  }

  public func go(to place: EditPlace) -> EditPlace {
    endGesture()
    let current = session.batch {
      let current = self.place()
      session.restore(place.checkpoint)
      return current
    }
    if let state = place.state as? State { (applyPlace ?? apply)(state) }
    restartTask(unless: self)
    return current
  }

  /// whom a step is registered with now: a task's own steps go apart
  private var owner: AnyObject { task?.owner ?? self }

  private func register(_ step: Step, _ name: String, _ target: AnyObject) {
    if let task, target === task.owner {
      self.task?.touched = true
      // an undo takes one of the task's steps off the undo stack, and
      // registers its redo: the count is of those left to undo
      if undoManager?.isUndoing != true { self.task?.depth += 1 }
    }
    undoManager?.registerStep(name, with: target) { [weak self] _ in self?.restore(step, name, target) }
  }

  /// undo, or redo: go back to `step`, and register going back to where
  /// the edit is now, under the same name
  private func restore(_ step: Step, _ name: String, _ target: AnyObject) {
    endGesture()
    let current = session.batch {
      let current = now()
      session.restore(step.checkpoint)
      return current
    }
    apply(step.state)
    if let task, target === task.owner, undoManager?.isUndoing == true { self.task?.depth -= 1 }
    register(current, name, target)
    restartTask(unless: target)
  }

  private func restartTask(unless target: AnyObject) {
    // a step from before the task, undone or redone during it: its own
    // steps are all undone by then (they lie above it), so the task starts
    // again from here, or its step would bring the undone change back
    if let task, target !== task.owner {
      undoManager?.forget(task.owner)
      self.task = (now(), task.owner, 0, false)
    }
  }
}

/// an open photo's edit at one moment, and what the app showed of it
public struct EditPlace {
  let checkpoint: EditSession.Checkpoint
  fileprivate let state: Any
}

/// the open photo's edit, for steps of undo that are not its alone. both only
/// queue, in line with its own steps
@MainActor
public protocol OpenEdit: AnyObject {
  var session: EditSession { get }
  func place() -> EditPlace
  /// answers where it was
  func go(to place: EditPlace) -> EditPlace
}

extension UndoManager {
  /// registers a step of undo, which `back` takes back
  @MainActor func registerStep<T: AnyObject>(_ name: String, with target: T, _ back: @escaping @MainActor (T) -> Void) {
    // a window's manager groups by event, which needs the main run loop;
    // one that does not gets a group per step, except while undoing or
    // redoing, which group what they register themselves
    let group = !groupsByEvent && !isUndoing && !isRedoing
    if group { beginUndoGrouping() }
    registerUndo(withTarget: target) { target in
      MainActor.assumeIsolated { back(target) }
    }
    setActionName(name)
    if group { endUndoGrouping() }
  }

  /// removeAllActions(withTarget:), also during an undo or a redo, and in the
  /// event that made a step: called then, it left empty steps behind, which
  /// Undo went through and did nothing. it waits until that is over
  @MainActor func forget(_ target: AnyObject) {
    let isRunning = isUndoing || isRedoing
    guard isRunning || groupingLevel > 0 else { return removeAllActions(withTarget: target) }
    let after = After(target)
    let ends: [Notification.Name] = isRunning ? [.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange]
      : [.NSUndoManagerDidCloseUndoGroup]
    for name in ends {
      after.observers.append(NotificationCenter.default.addObserver(forName: name, object: self, queue: nil) { [weak self] _ in
        MainActor.assumeIsolated {
          // a group within the event's
          guard isRunning || self?.groupingLevel == 0 else { return }
          self?.removeAllActions(withTarget: after.target)
          after.observers.forEach(NotificationCenter.default.removeObserver)
          after.observers = []
        }
      })
    }
  }

  /// it keeps the target: the undo manager does not
  @MainActor private final class After {
    let target: AnyObject
    var observers: [any NSObjectProtocol] = []
    init(_ target: AnyObject) { self.target = target }
  }
}
