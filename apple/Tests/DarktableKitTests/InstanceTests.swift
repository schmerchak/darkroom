import Foundation
import Testing
@testable import DarktableKit

/// second instances of a module: made, edited, renamed, moved and deleted
/// in the engine, as darktable's darkroom does (develop.c,
/// dt_dev_module_duplicate_ext; imageop.c, the instance menu's callbacks)
@Suite(.serialized) @MainActor
struct InstanceTests {
  func session() throws -> EditSession {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 400, height: 300)
    _ = try #require(s.render())
    return s
  }

  func instances(_ s: EditSession, _ op: String) -> [ModuleInfo] {
    s.modules().filter { $0.op == op }
  }

  func index(_ s: EditSession, _ id: String) -> Int? {
    s.modules().firstIndex { $0.id == id }
  }

  @Test func aDuplicateCopiesTheSettingsAndFollowsItsBase() throws {
    let s = try session()
    #expect(s.set(op: "exposure", field: "exposure", value: 1.25))
    #expect(s.newInstance(op: "exposure", duplicate: true))
    s.sync()
    let exposures = instances(s, "exposure")
    #expect(exposures.map(\.instance) == [0, 1])
    let second = try #require(exposures.last)
    #expect(second.enabled)
    #expect(second.fields.first { $0.name == "exposure" }?.value == 1.25)
    // right after its base in the pipe
    #expect(index(s, "exposure#1") == index(s, "exposure#0").map { $0 + 1 })
    // both pipes run it, once rendered
    _ = try #require(s.render())
    #expect(s.pipeState(draft: false).contains { $0.op == "exposure" && $0.instance == 1 && $0.enabled })
  }

  @Test func aNewInstanceStartsAtTheDefaults() throws {
    let s = try session()
    #expect(s.set(op: "exposure", field: "exposure", value: 1.25))
    #expect(s.newInstance(op: "exposure", duplicate: false))
    s.sync()
    let second = try #require(instances(s, "exposure").last)
    #expect(second.instance == 1)
    #expect(second.fields.first { $0.name == "exposure" }.map { $0.value == $0.defaultValue } == true)
  }

  @Test func modulesDarktableKeepsToOneInstanceRefuse() throws {
    let s = try session()
    #expect(s.modules().first { $0.op == "demosaic" }?.canMultiInstance == false)
    #expect(s.modules().first { $0.op == "exposure" }?.canMultiInstance == true)
    #expect(!s.newInstance(op: "demosaic", duplicate: true))
    #expect(!s.newInstance(op: "exposure", instance: 5, duplicate: true))
  }

  @Test func editsReachTheInstanceTheyName() throws {
    let s = try session()
    let base = try #require(s.render())
    let ev = try #require(s.get(op: "exposure", field: "exposure"))
    #expect(s.newInstance(op: "exposure", duplicate: false))
    s.sync()
    #expect(s.set(op: "exposure", instance: 1, field: "exposure", value: 1))
    #expect(s.get(op: "exposure", instance: 1, field: "exposure") == 1)
    #expect(s.get(op: "exposure", field: "exposure") == ev)
    let brighter = try #require(s.render())
    #expect(meanLevel(brighter) > meanLevel(base) * 1.2)
    #expect(s.setEnabled(op: "exposure", instance: 1, false))
    #expect(s.isEnabled(op: "exposure", instance: 1) == false)
    #expect(s.isEnabled(op: "exposure") == true)
    let off = try #require(s.render())
    #expect(abs(meanLevel(off) - meanLevel(base)) < 1e-4)
    // one that does not exist
    #expect(!s.set(op: "exposure", instance: 2, field: "exposure", value: 1))
    #expect(s.get(op: "exposure", instance: 2, field: "exposure") == nil)
  }

  @Test func aRenameIsTheInstancesName() throws {
    let s = try session()
    #expect(s.newInstance(op: "exposure", duplicate: true))
    s.sync()
    #expect(s.renameInstance(op: "exposure", instance: 1, name: "  shadows lift "))
    s.sync()
    let named = try #require(instances(s, "exposure").last)
    #expect(named.multiName == "shadows lift")
    #expect(named.multiNameHandEdited)
    // an empty name goes back to darktable's own
    #expect(s.renameInstance(op: "exposure", instance: 1, name: ""))
    s.sync()
    let cleared = try #require(instances(s, "exposure").last)
    #expect(!cleared.multiNameHandEdited)
    #expect(cleared.multiName != "shadows lift")
  }

  @Test func deletingTheFirstInstanceRenumbersTheNext() throws {
    let s = try session()
    #expect(!s.deleteInstance(op: "exposure", instance: 0))
    #expect(s.newInstance(op: "exposure", duplicate: false))
    s.sync()
    #expect(s.set(op: "exposure", instance: 1, field: "exposure", value: 2))
    #expect(s.deleteInstance(op: "exposure", instance: 0))
    s.sync()
    let left = instances(s, "exposure")
    #expect(left.map(\.instance) == [0])
    #expect(left.first?.fields.first { $0.name == "exposure" }?.value == 2)
    _ = try #require(s.render())
    #expect(s.pipeState(draft: false).filter { $0.op == "exposure" }.map(\.instance) == [0])
    #expect(s.history.allSatisfy { $0.op != "exposure" || $0.instance == 0 })
    // the last one stays
    #expect(!s.deleteInstance(op: "exposure", instance: 0))
  }

  @Test func anInstanceMovesWhereDarktableAllows() throws {
    let s = try session()
    #expect(s.newInstance(op: "exposure", duplicate: true))
    s.sync()
    let second = try #require(s.modules().first { $0.id == "exposure#1" })
    #expect(second.canMoveLater)
    // past the next module shown, toneequal: mask manager is hidden and
    // tonemap deprecated
    let ids = s.modules().map(\.id)
    let at = try #require(ids.firstIndex(of: "exposure#1"))
    let next = try #require(s.modules()[(at + 1)...].first { !$0.hidden && !$0.deprecated })
    #expect(s.moveInstance(op: "exposure", instance: 1, later: true))
    s.sync()
    #expect(index(s, "exposure#1") == index(s, next.id).map { $0 + 1 })
    // and back before it
    #expect(s.moveInstance(op: "exposure", instance: 1, later: false))
    s.sync()
    #expect(index(s, "exposure#1") == index(s, next.id).map { $0 - 1 })
    // a fence stays where it is
    let demosaic = try #require(s.modules().first { $0.op == "demosaic" })
    #expect(!demosaic.canMoveLater && !demosaic.canMoveEarlier)
    #expect(!s.moveInstance(op: "demosaic", instance: 0, later: true))
    // the pipe runs them in the order listed
    #expect(s.moveInstance(op: "exposure", instance: 1, later: true))
    _ = try #require(s.render())
    let piped = s.pipeState(draft: false).map { "\($0.op)#\($0.instance)" }
    #expect(piped == s.modules().map(\.id).filter(piped.contains))
  }

  @Test func undoBringsBackTheInstancesThereWere() throws {
    let s = try session()
    let base = try #require(s.render())
    let ids = s.modules().map(\.id)
    let history = s.history
    let beforeNew = s.checkpoint()
    #expect(s.newInstance(op: "exposure", duplicate: false))
    s.sync()
    #expect(s.set(op: "exposure", instance: 1, field: "exposure", value: 1.5))
    let bright = try #require(s.render())
    #expect(s.renameInstance(op: "exposure", instance: 1, name: "lift"))
    #expect(s.moveInstance(op: "exposure", instance: 1, later: true))
    s.sync()
    let edited = s.modules().map(\.id)
    let afterMove = s.checkpoint()
    #expect(s.deleteInstance(op: "exposure", instance: 0))
    s.sync()
    #expect(instances(s, "exposure").count == 1)

    // undo the delete: both, the second renamed and moved
    let afterDelete = s.checkpoint()
    s.restore(afterMove)
    s.sync()
    #expect(s.modules().map(\.id) == edited)
    #expect(instances(s, "exposure").last?.multiName == "lift")
    #expect(s.get(op: "exposure", instance: 1, field: "exposure") == 1.5)
    // undo everything
    s.restore(beforeNew)
    let undone = try #require(s.render())
    #expect(s.modules().map(\.id) == ids)
    #expect(s.history == history)
    #expect(abs(meanLevel(undone) - meanLevel(base)) < 1e-4)
    #expect(s.pipeState(draft: false).filter { $0.op == "exposure" }.count == 1)
    // and redo it all
    s.restore(afterDelete)
    _ = try #require(s.render())
    #expect(instances(s, "exposure").count == 1)
    s.restore(afterMove)
    let redone = try #require(s.render())
    #expect(abs(meanLevel(redone) - meanLevel(bright)) < 1e-3)
  }

  @Test func draftAndFullPipesStayInStepThroughInstances() throws {
    let s = try session()
    func draft(_ edit: () -> Void) throws {
      s.setDraft(0.25)
      edit()
      _ = try #require(s.render())
    }
    try draft { _ = s.newInstance(op: "exposure", duplicate: true) }
    try draft { _ = s.set(op: "exposure", instance: 1, field: "exposure", value: 1) }
    try draft { _ = s.moveInstance(op: "exposure", instance: 1, later: true) }
    s.setDraft(1)
    _ = try #require(s.render())
    #expect(s.pipeState(draft: true) == s.pipeState(draft: false))
    try draft { _ = s.deleteInstance(op: "exposure", instance: 0) }
    s.setDraft(1)
    _ = try #require(s.render())
    #expect(s.pipeState(draft: true) == s.pipeState(draft: false))
    #expect(s.pipeState(draft: false).filter { $0.op == "exposure" }.count == 1)
  }

  // the sidecar carries the instances to another library, as a copy of
  // the raw and its XMP imported elsewhere is read
  @Test func savedInstancesComeBackFromTheSidecar() throws {
    let path = Fixture.raw
    var saved: [String] = []
    do {
      let s = try #require(Fixture.engine.open(path: path))
      #expect(s.newInstance(op: "exposure", duplicate: false))
      #expect(s.newInstance(op: "exposure", duplicate: false))
      s.sync()
      #expect(s.set(op: "exposure", instance: 1, field: "exposure", value: 0.75))
      #expect(s.set(op: "exposure", instance: 2, field: "exposure", value: -0.5))
      #expect(s.renameInstance(op: "exposure", instance: 2, name: "pull"))
      #expect(s.moveInstance(op: "exposure", instance: 2, later: true))
      s.sync()
      saved = s.modules().map(\.id)
      #expect(s.save())
    }
    let copy = Fixture.scratch.appending(path: "copy-\(UUID().uuidString).cr2").path
    try FileManager.default.copyItem(atPath: path, toPath: copy)
    try FileManager.default.copyItem(atPath: path + ".xmp", toPath: copy + ".xmp")
    let s = try #require(Fixture.engine.open(path: copy))
    let exposures = instances(s, "exposure")
    #expect(exposures.map(\.instance).sorted() == [0, 1, 2])
    #expect(s.get(op: "exposure", instance: 1, field: "exposure") == 0.75)
    #expect(s.get(op: "exposure", instance: 2, field: "exposure") == -0.5)
    let pull = try #require(exposures.first { $0.instance == 2 })
    #expect(pull.multiName == "pull" && pull.multiNameHandEdited)
    // in the places they had, the moved one too
    #expect(s.modules().map(\.id) == saved)
  }
}
