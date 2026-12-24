import CDTEngine
import Foundation
import Testing
@testable import DarktableKit

/// undo in the engine: a checkpoint keeps the history as it stands once
/// what was queued before it is applied, and restoring it brings that
/// history back, as darktable's own undo swaps whole histories
/// (src/libs/history.c, _pop_undo)
@Suite(.serialized) @MainActor
struct EngineUndoTests {
  // a checkpoint released before a pass took it leaves a release mark in
  // the queue; a value queued after it compared the mark's missing module
  // name, and crashed
  @Test func aValueQueuedAfterAReleasedCheckpointIsApplied() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 200, height: 150)
    _ = try #require(session.render())
    do { _ = session.checkpoint() }
    #expect(session.set(op: "exposure", field: "exposure", value: 1.5))
    _ = try #require(session.render())
    #expect(session.get(op: "exposure", field: "exposure") == 1.5)
  }

  @Test func restoringACheckpointBringsBackTheEditAndItsHistory() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 400, height: 300)
    let base = try #require(session.render())
    let history = session.history
    let pipe = session.pipeState(draft: false)
    let ev = try #require(session.get(op: "exposure", field: "exposure"))

    let before = session.checkpoint()
    session.batch {
      session.set(op: "exposure", field: "exposure", value: ev + 1)
      session.setEnabled(op: "colorbalancergb", true)
      session.set(op: "colorbalancergb", field: "chroma_global", value: 0.3)
    }
    let edited = try #require(session.render())
    #expect(meanLevel(edited) > meanLevel(base) * 1.1)
    #expect(session.history.count > history.count)

    // undo: the state now kept for a redo, then the one before restored
    let after = session.checkpoint()
    session.restore(before)
    let undone = try #require(session.render())
    #expect(undone.generation == session.generation)
    #expect(abs(meanLevel(undone) - meanLevel(base)) < 1e-4)
    #expect(session.history == history)
    #expect(session.pipeState(draft: false) == pipe)
    #expect(session.get(op: "exposure", field: "exposure") == ev)
    #expect(session.isEnabled(op: "colorbalancergb") == false)

    // redo
    session.restore(after)
    let redone = try #require(session.render())
    #expect(abs(meanLevel(redone) - meanLevel(edited)) < 1e-4)
    #expect(session.get(op: "exposure", field: "exposure").map { abs($0 - (ev + 1)) < 1e-6 } == true)
    #expect(session.get(op: "colorbalancergb", field: "chroma_global").map { abs($0 - 0.3) < 1e-6 } == true)
  }

  /// an undo releases the step it restores as soon as it has queued it:
  /// the restore still happens
  @Test func aCheckpointReleasedAfterItsRestoreIsQueuedStillRestores() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 400, height: 300)
    _ = try #require(session.render())
    let ev = try #require(session.get(op: "exposure", field: "exposure"))
    do {
      let before = session.checkpoint()
      session.set(op: "exposure", field: "exposure", value: ev + 1)
      session.restore(before)
    }
    _ = try #require(session.render())
    #expect(session.get(op: "exposure", field: "exposure") == ev)
  }

  /// a change queued after a checkpoint, before any pass applied either,
  /// is not folded into one queued before it: the checkpoint lies between
  @Test func aCheckpointSeparatesQueuedChangesToOneSetting() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 400, height: 300)
    _ = try #require(session.render())
    session.set(op: "exposure", field: "exposure", value: 1)
    let between = session.checkpoint()
    session.set(op: "exposure", field: "exposure", value: 2)
    _ = try #require(session.render())
    #expect(session.get(op: "exposure", field: "exposure") == 2)
    session.restore(between)
    _ = try #require(session.render())
    #expect(session.get(op: "exposure", field: "exposure") == 1)
  }

  /// picking a menu's current value, or switching on a module that is on,
  /// changes nothing and leaves the history alone
  @Test func aChangeToTheSameValueWritesNoHistory() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 400, height: 300)
    _ = try #require(session.render())
    let history = session.history
    let method = try #require(session.get(op: "demosaic", field: "demosaicing_method"))
    session.set(op: "demosaic", field: "demosaicing_method", value: method)
    session.setEnabled(op: "exposure", true)
    _ = try #require(session.render())
    #expect(session.history == history)
    // a real change still does
    session.set(op: "exposure", field: "exposure", value: 1.5)
    _ = try #require(session.render())
    #expect(session.history.count == history.count + 1)
  }

  /// undo after a save, then a save again, writes the history the edit
  /// had before: the undone change is gone from the sidecar, not reverted
  /// by another entry
  @Test func savingAfterUndoWritesTheEarlierHistory() throws {
    let path = Fixture.raw
    let session = try #require(Fixture.engine.open(path: path))
    // an edit first: an image without one has no sidecar
    session.set(op: "exposure", field: "exposure", value: 0.5)
    #expect(session.save())
    let saved = try SaveTests().historyEnd(path)
    let before = session.checkpoint()
    session.set(op: "crop", field: "cx", value: 0.25)
    #expect(session.save())
    #expect(try SaveTests().historyEnd(path) == saved + 1)
    session.restore(before)
    #expect(session.save())
    #expect(try SaveTests().historyEnd(path) == saved)
    let reopened = try #require(Fixture.engine.open(path: path))
    #expect(reopened.get(op: "exposure", field: "exposure") == 0.5)
    #expect(reopened.get(op: "crop", field: "cx") == 0)
  }
}

/// Reset All Settings: the history discarded as darktable's history
/// reset discards it (libs/history.c gui_reset), undone by a checkpoint
@Suite(.serialized) @MainActor
struct DiscardHistoryTests {
  @Test func discardingGoesBackToTheImagesStartAndUndoBringsTheEditBack() throws {
    let path = Fixture.raw
    let session = try #require(Fixture.engine.open(path: path))
    session.setViewport(width: 400, height: 300)
    let base = try #require(session.render())
    let history = session.history
    let ev = try #require(session.get(op: "exposure", field: "exposure"))
    func instances(_ op: String) -> Int { session.modules().filter { $0.op == op }.count }

    session.batch {
      session.set(op: "exposure", field: "exposure", value: ev + 1)
      session.setEnabled(op: "colorbalancergb", true)
      session.set(op: "colorbalancergb", field: "chroma_global", value: 0.3)
    }
    #expect(session.newInstance(op: "exposure", duplicate: true))
    session.sync()
    #expect(instances("exposure") == 2)
    let edited = try #require(session.render())
    let editedHistory = session.history
    #expect(session.save())

    let before = session.checkpoint()
    #expect(session.discardHistory())
    session.sync()
    // the start: the auto-applied presets, one instance of each module
    #expect(session.history == history)
    #expect(session.get(op: "exposure", field: "exposure") == ev)
    #expect(session.isEnabled(op: "colorbalancergb") == false)
    #expect(instances("exposure") == 1)
    let reset = try #require(session.render())
    #expect(abs(meanLevel(reset) - meanLevel(base)) < 1e-4)

    // undo
    session.restore(before)
    session.sync()
    #expect(session.history == editedHistory)
    #expect(instances("exposure") == 2)
    let undone = try #require(session.render())
    #expect(abs(meanLevel(undone) - meanLevel(edited)) < 1e-4)

    // a save after the reset writes the start's history
    #expect(session.discardHistory())
    #expect(session.save())
    let reopened = try #require(Fixture.engine.open(path: path))
    #expect(reopened.history == history)
  }

  // Reset All Settings is grayed while the edit is the image's start: an
  // image never edited opens there, an edit leaves it and undo comes back.
  // an edited image's start is known once it was reset
  @Test func atDefaultsFollowsTheEdit() throws {
    let path = Fixture.raw
    let session = try #require(Fixture.engine.open(path: path))
    #expect(session.atDefaults)
    let ev = try #require(session.get(op: "exposure", field: "exposure"))
    let before = session.checkpoint()
    session.set(op: "exposure", field: "exposure", value: ev + 1)
    session.sync()
    #expect(!session.atDefaults)
    // the same value again, though the history has an item more
    session.set(op: "exposure", field: "exposure", value: ev)
    session.sync()
    #expect(session.atDefaults)
    session.set(op: "exposure", field: "exposure", value: ev + 1)
    session.restore(before)
    session.sync()
    #expect(session.atDefaults)

    session.set(op: "exposure", field: "exposure", value: ev + 1)
    session.sync()
    #expect(session.save())
    let reopened = try #require(Fixture.engine.open(path: path))
    #expect(!reopened.atDefaults)
    #expect(reopened.discardHistory())
    reopened.sync()
    #expect(reopened.atDefaults)
  }
}

/// what the app keeps of an edit for undo, in tests: a module's values
@MainActor
final class FakeEditor {
  let session: EditSession
  var values: [String: Double] = [:]
  lazy var undo = EditUndo(session: session, capture: { self.values }, apply: { self.values = $0 })

  init(_ session: EditSession) { self.session = session }

  /// as EditorModel.set: no step for a value the setting has
  func set(_ field: String, _ value: Double, name: String = "Exposure") {
    undo.edit(name) {
      guard values[field] != value, session.set(op: "exposure", field: field, value: value) else { return false }
      values[field] = value
      return true
    }
  }
}

@Suite(.serialized) @MainActor
struct EditUndoTests {
  /// grouping by event needs the main run loop, which a test does not run
  func manager() -> UndoManager {
    let m = UndoManager()
    m.groupsByEvent = false
    return m
  }

  /// one user action
  func event(_ m: UndoManager, _ body: () -> Void) { body() }

  func editor() throws -> (FakeEditor, UndoManager) {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 400, height: 300)
    _ = try #require(session.render())
    let e = FakeEditor(session)
    e.values["exposure"] = session.get(op: "exposure", field: "exposure")
    let m = manager()
    e.undo.undoManager = m
    return (e, m)
  }

  @Test func eachEditIsOneStepNamedForIt() throws {
    let (e, m) = try editor()
    let start = e.values
    event(m) { e.set("exposure", 1.0) }
    event(m) { e.set("black", 0.01, name: "Black Level") }
    #expect(m.canUndo)
    #expect(m.undoActionName == "Black Level")
    m.undo()
    #expect(m.undoActionName == "Exposure")
    #expect(m.redoActionName == "Black Level")
    #expect(e.values["black"] == nil || e.values["black"] != 0.01)
    #expect(e.values["exposure"] == 1.0)
    m.undo()
    #expect(e.values == start)
    #expect(!m.canUndo)
  }

  @Test func aDragIsOneStep() throws {
    let (e, m) = try editor()
    let start = e.values
    e.undo.beginGesture()
    for ev in stride(from: 0.1, through: 2.0, by: 0.1) {
      event(m) { e.set("exposure", ev) }
    }
    event(m) { e.undo.endGesture() }
    #expect(m.canUndo)
    m.undo()
    #expect(e.values == start)
    #expect(!m.canUndo)
    m.redo()
    #expect(abs((e.values["exposure"] ?? 0) - 2.0) < 1e-9)
  }

  @Test func aGestureThatChangesNothingIsNoStep() throws {
    let (e, m) = try editor()
    e.undo.beginGesture()
    e.undo.endGesture()
    #expect(!m.canUndo)
  }

  @Test func aCanceledGestureLeavesNoStepAndNoChange() throws {
    let (e, m) = try editor()
    let start = e.values
    let history = e.session.history
    let before = try #require(e.session.render())
    e.undo.beginGesture()
    event(m) { e.set("exposure", 2.0) }
    e.undo.cancelGesture()
    #expect(!m.canUndo)
    #expect(e.values == start)
    let after = try #require(e.session.render())
    #expect(abs(meanLevel(after) - meanLevel(before)) < 1e-6)
    #expect(e.session.history == history)
  }

  @Test func anEditThatChangesNothingIsNoStep() throws {
    let (e, m) = try editor()
    let ev = try #require(e.values["exposure"])
    event(m) { e.set("exposure", ev) }
    #expect(!m.canUndo)
  }

  /// undo puts the engine back too, not only the values shown: the frame
  /// after undo is the frame before the edit
  @Test func undoAndRedoRestoreTheEngine() throws {
    let (e, m) = try editor()
    let base = try #require(e.session.render())
    event(m) { e.set("exposure", 2.0) }
    let edited = try #require(e.session.render())
    #expect(meanLevel(edited) > meanLevel(base) * 1.1)
    m.undo()
    let undone = try #require(e.session.render())
    #expect(abs(meanLevel(undone) - meanLevel(base)) < 1e-4)
    m.redo()
    let redone = try #require(e.session.render())
    #expect(abs(meanLevel(redone) - meanLevel(edited)) < 1e-4)
    #expect(e.values["exposure"] == 2.0)
  }

  /// undo and redo never wait for a render: they only queue
  @Test func undoAndRedoQueueWithoutRendering() throws {
    let (e, m) = try editor()
    let generation = e.session.generation
    event(m) { e.set("exposure", 2.0) }
    event(m) { e.set("exposure", 1.0) }
    m.undo()
    m.undo()
    m.redo()
    #expect(e.session.generation > generation)
    let frame = try #require(e.session.render())
    #expect(frame.generation == e.session.generation)
    #expect(e.session.get(op: "exposure", field: "exposure") == 2.0)
  }

  @Test func anEditAfterUndoDropsTheRedo() throws {
    let (e, m) = try editor()
    event(m) { e.set("exposure", 2.0) }
    m.undo()
    #expect(m.canRedo)
    event(m) { e.set("exposure", 1.0) }
    #expect(!m.canRedo)
    m.undo()
    _ = try #require(e.session.render())
    #expect(e.session.get(op: "exposure", field: "exposure") != 1.0)
  }
}

/// a modal task (crop mode) as one step of undo: its edits are steps of
/// their own while it lasts, and one step named for the task once it is
/// done (design-adjust.md 4, Undo)
@Suite(.serialized) @MainActor
struct EditUndoTaskTests {
  func editor() throws -> (FakeEditor, UndoManager) {
    try EditUndoTests().editor()
  }

  @Test func aTaskDoneIsOneStepNamedForIt() throws {
    let (e, m) = try editor()
    e.set("exposure", 1.0)
    let before = e.values
    e.undo.beginTask()
    #expect(e.undo.inTask)
    e.set("exposure", 1.5, name: "Crop Aspect")
    e.set("black", 0.01, name: "Black Level")
    e.undo.endTask("Crop")
    #expect(!e.undo.inTask)
    #expect(m.undoActionName == "Crop")
    m.undo()
    #expect(e.values == before)
    // the step before the session is still there, apart
    #expect(m.undoActionName == "Exposure")
    m.redo()
    #expect(e.values["exposure"] == 1.5)
    #expect(e.values["black"] == 0.01)
    #expect(!m.canRedo)
  }

  @Test func undoInsideATaskStepsThroughItsOwnChanges() throws {
    let (e, m) = try editor()
    let start = e.values
    e.undo.beginTask()
    e.set("exposure", 1.5, name: "Crop Aspect")
    e.set("black", 0.01, name: "Black Level")
    #expect(m.undoActionName == "Black Level")
    m.undo()
    #expect(m.undoActionName == "Crop Aspect")
    #expect(e.values["black"] == start["black"])
    e.undo.endTask("Crop")
    // the undone change is not part of the step
    #expect(m.undoActionName == "Crop")
    #expect(!m.canRedo)
    m.undo()
    #expect(e.values == start)
    #expect(!m.canUndo)
  }

  @Test func aTaskWhoseChangesWereAllUndoneIsNoStep() throws {
    let (e, m) = try editor()
    e.undo.beginTask()
    e.set("exposure", 1.5)
    m.undo()
    e.undo.endTask("Crop")
    #expect(!m.canUndo)
    #expect(!m.canRedo)
  }

  @Test func aCanceledTaskLeavesNoStepAndNoChange() throws {
    let (e, m) = try editor()
    e.set("exposure", 1.0)
    _ = try #require(e.session.render())
    let values = e.values
    let history = e.session.history
    e.undo.beginTask()
    e.set("exposure", 1.5)
    e.undo.beginGesture()
    e.set("black", 0.01)
    e.undo.endGesture()
    e.undo.cancelTask()
    #expect(!e.undo.inTask)
    #expect(e.values == values)
    _ = try #require(e.session.render())
    #expect(e.session.history == history)
    #expect(m.undoActionName == "Exposure")
    #expect(!m.canRedo)
  }

  /// undo past the session's start undoes what came before it: the
  /// session then starts from there, and its step never brings it back
  @Test func undoPastTheTasksStartMovesItsStart() throws {
    let (e, m) = try editor()
    let start = e.values
    e.set("exposure", 1.0)
    e.undo.beginTask()
    e.set("black", 0.01, name: "Black Level")
    m.undo()
    m.undo()
    #expect(e.values == start)
    e.set("black", 0.02, name: "Black Level")
    e.undo.endTask("Crop")
    m.undo()
    #expect(e.values == start)
    #expect(!m.canUndo)
  }

  /// there the task's own steps are gone from Redo too, with no empty ones
  /// left in their place
  @Test func redoAfterUndoPastTheTasksStart() throws {
    let (e, m) = try editor()
    e.set("exposure", 1.0)
    let edited = e.values
    e.undo.beginTask()
    e.set("black", 0.01, name: "Black Level")
    e.set("black", 0.02, name: "Black Level")
    for _ in 0..<3 { m.undo() }
    #expect(!m.canUndo && m.canRedo && m.redoActionName == "Exposure")
    m.redo()
    #expect(e.values == edited)
    #expect(!m.canRedo && m.undoActionName == "Exposure")
    // and the other way: a step redone from before a task
    m.undo()
    e.undo.endTask("Crop")
    #expect(!m.canUndo && m.canRedo)
  }

  @Test func aDragInsideATaskIsOneOfItsSteps() throws {
    let (e, m) = try editor()
    let start = e.values
    e.undo.beginTask()
    e.undo.beginGesture()
    for ev in stride(from: 0.1, through: 1.0, by: 0.1) { e.set("exposure", ev) }
    e.undo.endGesture()
    #expect(e.undo.inTask)
    #expect(m.undoActionName == "Exposure")
    e.undo.endTask("Crop")
    m.undo()
    #expect(e.values == start)
    #expect(!m.canUndo)
  }

  // a mask drawn in darktable
  @Test func undoingAResetBringsTheMasksBack() throws {
    let path = Fixture.raw
    let first = try #require(Fixture.engine.open(path: path)), photo = first.libraryID
    first.set(op: "exposure", field: "exposure", value: 1)
    #expect(first.save())
    // a circle: its center, radius and border
    #expect(dte_library_exec("""
      INSERT INTO main.masks_history (imgid, num, formid, form, name, version, points, points_count, source)
      SELECT imgid, MAX(num), 1234, 1, 'circle', 6, x'0000003F0000003F0000803E0000003D', 1, zeroblob(8)
      FROM main.history WHERE imgid = \(photo)
      """) == 0)
    let session = try #require(Fixture.engine.open(photo: photo))
    #expect(dte_test_mask_count(session.handle) == 1)
    let before = session.checkpoint()
    session.discardHistory()
    session.sync()
    #expect(dte_test_mask_count(session.handle) == 0)
    let after = session.checkpoint()
    session.restore(before)
    session.sync()
    #expect(dte_test_mask_count(session.handle) == 1)
    // and a redo has none again
    session.restore(after)
    session.sync()
    #expect(dte_test_mask_count(session.handle) == 0)
  }
}

/// what is queued before a pass takes it
@Suite(.serialized) @MainActor
struct QueueTests {
  // a value switches its module on, so the order counts
  @Test func theLastChangeToAModuleWins() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setEnabled(op: "velvia", true)
    session.set(op: "velvia", field: "strength", value: 40)
    session.setEnabled(op: "velvia", false)
    #expect(session.isEnabled(op: "velvia") == false)
    session.sync()
    #expect(session.isEnabled(op: "velvia") == false)
    #expect(session.get(op: "velvia", field: "strength") == 40)
    session.set(op: "velvia", field: "strength", value: 30)
    session.setEnabled(op: "velvia", false)
    session.set(op: "velvia", field: "strength", value: 50)
    session.sync()
    #expect(session.isEnabled(op: "velvia") == true)
    #expect(session.get(op: "velvia", field: "strength") == 50)
  }

  @Test func aCheckpointThatIsGoneIsNotSaved() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let id = dte_session_checkpoint(session.handle)
    session.set(op: "exposure", field: "exposure", value: 1)
    dte_session_forget(session.handle, id)
    #expect(dte_session_save_checkpoint(session.handle, id) != 0)
    #expect(session.save())
  }
}
