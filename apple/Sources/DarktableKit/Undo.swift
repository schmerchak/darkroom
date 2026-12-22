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
public final class EditUndo<State> {
  /// the window's; nil records nothing
  public weak var undoManager: UndoManager?
  private let session: EditSession
  private let capture: () -> State
  private let apply: (State) -> Void

  private struct Step {
    let checkpoint: EditSession.Checkpoint
    let state: State
  }

  /// a drag under way: the step before it, and its name once an edit
  /// changed something
  private var gesture: (before: Step, name: String?)?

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
      return changed
    }
    let (before, changed) = session.batch { (now(), body()) }
    if changed { register(before, name) }
    return changed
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
    if let name = gesture.name { register(gesture.before, name) }
  }

  private func register(_ step: Step, _ name: String) {
    guard let undoManager else { return }
    // a window's manager groups by event, which needs the main run loop;
    // one that does not gets a group per step, except while undoing or
    // redoing, which group what they register themselves
    let group = !undoManager.groupsByEvent && !undoManager.isUndoing && !undoManager.isRedoing
    if group { undoManager.beginUndoGrouping() }
    undoManager.registerUndo(withTarget: self) { $0.restore(step, name) }
    undoManager.setActionName(name)
    if group { undoManager.endUndoGrouping() }
  }

  /// undo, or redo: go back to `step`, and register going back to where
  /// the edit is now, under the same name
  private func restore(_ step: Step, _ name: String) {
    endGesture()
    let current = session.batch {
      let current = now()
      session.restore(step.checkpoint)
      return current
    }
    apply(step.state)
    register(current, name)
  }
}
