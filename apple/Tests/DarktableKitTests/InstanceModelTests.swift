import Foundation
import Testing
@testable import DarktableKit

/// how the inspector names a module's instances
@Suite(.serialized) @MainActor
struct InstanceNameTests {
  /// the modules of an image with three exposures, the third named
  func modules() throws -> [ModuleInfo] {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    #expect(s.newInstance(op: "exposure", duplicate: false))
    #expect(s.newInstance(op: "exposure", duplicate: false))
    s.sync()
    #expect(s.renameInstance(op: "exposure", instance: 2, name: "pull"))
    s.sync()
    return s.modules()
  }

  @Test func instancesAreNumberedOrNamed() throws {
    let names = InstanceNames.labels(of: try modules())
    #expect(names["exposure#0"]?.title("exposure") == "Exposure")
    #expect(names["exposure#1"]?.title("exposure") == "Exposure 2")
    #expect(names["exposure#2"]?.title("exposure") == "pull")
    #expect(names["exposure#2"]?.named == true)
    // a module with one instance is its name alone
    #expect(names["colorin#0"]?.title("input color profile") == "Input Color Profile")
    #expect(names["colorin#0"]?.sentence("input color profile") == "Input color profile")
    #expect(names["exposure#1"]?.sentence("exposure") == "Exposure 2")
  }

  // the number is the instance's rank, by when it was made: a gap left by
  // a deleted one closes
  @Test func numbersFollowTheOrderOfCreation() {
    #expect(InstanceNames.rank(of: 5, among: [0, 5, 3]) == 3)
    #expect(InstanceNames.rank(of: 0, among: [0, 5, 3]) == 1)
    #expect(InstanceNames.rank(of: 3, among: [3]) == 1)
  }

  @Test func aSearchFindsAnInstanceByItsNameOrItsModules() throws {
    let names = InstanceNames.labels(of: try modules())
    let pull = try #require(names["exposure#2"]).searchable("exposure")
    #expect(InspectorSearch.fit("pull", in: pull) == .wordStart)
    #expect(InspectorSearch.fit("expo", in: pull) == .wordStart)
  }
}

/// an edit whose result the app reads back later, as an instance made or
/// removed is: one step of undo, registered once it is shown
@Suite(.serialized) @MainActor
struct DeferredUndoTests {
  @Test func aDeferredEditIsOneStep() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 200, height: 150)
    _ = try #require(session.render())
    let e = FakeEditor(session)
    e.values["instances"] = 1
    let m = UndoManager()
    m.groupsByEvent = false
    e.undo.undoManager = m

    let pending = try #require(e.undo.prepare { session.newInstance(op: "exposure", duplicate: true) })
    #expect(!m.canUndo)
    session.sync()
    #expect(session.modules().filter { $0.op == "exposure" }.count == 2)
    e.values["instances"] = 2
    e.undo.commit(pending, "Duplicate Exposure")
    #expect(m.undoActionName == "Duplicate Exposure")

    m.undo()
    #expect(e.values["instances"] == 1)
    session.sync()
    #expect(session.modules().filter { $0.op == "exposure" }.count == 1)
    m.redo()
    #expect(e.values["instances"] == 2)
    session.sync()
    #expect(session.modules().filter { $0.op == "exposure" }.count == 2)
  }

  @Test func aDeferredEditThatQueuedNothingIsNoStep() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let e = FakeEditor(session)
    let m = UndoManager()
    m.groupsByEvent = false
    e.undo.undoManager = m
    #expect(e.undo.prepare { session.newInstance(op: "demosaic", duplicate: true) } == nil)
    #expect(!m.canUndo)
  }
}
