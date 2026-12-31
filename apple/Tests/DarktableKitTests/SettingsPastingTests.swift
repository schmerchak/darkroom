import CDTEngine
import Foundation
import Testing
@testable import DarktableKit

/// edit settings from one photo to others, and back with undo
@Suite(.serialized) @MainActor
struct SettingsPastingTests {
  let folder = emptyFolder("pasting")
  let undo = UndoManager()

  init() {
    _ = Fixture.engine
    undo.groupsByEvent = false
  }

  private func add(_ url: URL) throws -> Int {
    guard case .added(let photo, _) = PhotoLibrary.add(url.path) else { throw EngineError(description: "\(url) was not added") }
    return photo
  }
  private func raw(_ name: String, from: URL = Fixture.repo.appending(path: "src/tests/integration/images/mire1.cr2")) throws -> Int {
    let url = folder.appending(path: name)
    try FileManager.default.copyItem(at: from, to: url)
    return try add(url)
  }
  private func jpeg(_ name: String) throws -> Int {
    let url = folder.appending(path: name)
    try PhotoTrashTests.picture.write(to: url)
    return try add(url)
  }
  private func open(_ photo: Int) throws -> EditSession { try #require(Fixture.engine.open(photo: photo)) }
  /// edits a photo and closes it
  private func edit(_ photo: Int, _ change: (EditSession) -> Void) throws {
    let s = try open(photo)
    change(s)
    #expect(s.save())
  }
  private func rows(_ photo: Int, of tables: [String] = ["history", "masks_history", "module_order", "history_hash"]) -> [String] {
    let text = dte_test_rows(Int32(photo))
    defer { dte_free(text) }
    return String(cString: text!).split(separator: "\n").map(String.init).filter { row in tables.contains { row.hasPrefix($0 + " ") } }
  }
  /// the open photo's own steps of undo
  private func steps(_ session: EditSession) -> EditUndo<Int> {
    let steps = EditUndo(session: session, capture: { 0 }, apply: { _ in })
    steps.undoManager = undo
    return steps
  }
  private func pasting(_ groups: SettingsGroups = .standard) -> SettingsPasting {
    let p = SettingsPasting(defaults: Fixture.defaults())
    p.groups = groups
    p.undoManager = undo
    return p
  }
  private func value(_ photo: Int, _ op: String, _ field: String) throws -> Double { try #require(try open(photo).get(op: op, field: field)) }
  private func paste(_ from: Int, _ to: [Int], _ groups: SettingsGroups = .standard) async -> SettingsPasting {
    let p = pasting(groups)
    p.copy(from, nil)
    p.paste(into: to, names: Dictionary(uniqueKeysWithValues: to.map { ($0, "\($0).cr2") }))
    await p.finished()
    return p
  }

  @Test func theChoiceIsKept() {
    let defaults = Fixture.defaults()
    #expect(SettingsPasting(defaults: defaults).groups == .standard && !SettingsGroups.standard.contains(.crop))
    SettingsPasting(defaults: defaults).groups = [.light, .crop]
    #expect(SettingsPasting(defaults: defaults).groups == [.light, .crop])
  }

  @Test func onlyTheChosenGroupsArePasted() async throws {
    let a = try raw("A.cr2"), b = try raw("B.cr2")
    try edit(a) {
      $0.set(op: "exposure", field: "exposure", value: 1.5)
      $0.set(op: "colorbalancergb", field: "contrast", value: 0.2)
      $0.set(op: "colorbalancergb", field: "vibrance", value: 0.3)
      $0.set(op: "contrastntexture", field: "gain_shadows", value: 0.6)
      $0.set(op: "contrastntexture", field: "gain_coarse", value: 0.5)
      $0.set(op: "crop", field: "cx", value: 0.1)
      $0.set(op: "sharpen", field: "amount", value: 1.25)
    }
    try edit(b) {
      $0.set(op: "colorbalancergb", field: "vibrance", value: -0.4)
      $0.set(op: "contrastntexture", field: "gain_medium", value: -0.25)
      $0.set(op: "crop", field: "cx", value: 0.2)
    }
    #expect(await paste(a, [b], .light).trouble == nil)
    #expect(try value(b, "exposure", "exposure") == 1.5)
    #expect(abs(try value(b, "colorbalancergb", "contrast") - 0.2) < 1e-6)
    #expect(abs(try value(b, "colorbalancergb", "vibrance") + 0.4) < 1e-6)
    // Highlights and Shadows go with Light, Texture and Clarity with Presence
    #expect(abs(try value(b, "contrastntexture", "gain_shadows") - 0.6) < 1e-6)
    #expect(try value(b, "contrastntexture", "gain_medium") == -0.25 && value(b, "contrastntexture", "gain_coarse") == 0)
    #expect(abs(try value(b, "crop", "cx") - 0.2) < 1e-6)
    #expect(try open(b).isEnabled(op: "sharpen") == open(a).isEnabled(op: "sharpen") || value(b, "sharpen", "amount") != 1.25)

    _ = await paste(a, [b], .presence)
    #expect(abs(try value(b, "colorbalancergb", "vibrance") - 0.3) < 1e-6)
    #expect(try value(b, "contrastntexture", "gain_medium") == 0 && value(b, "contrastntexture", "gain_coarse") == 0.5)
    #expect(abs(try value(b, "contrastntexture", "gain_shadows") - 0.6) < 1e-6)
    _ = await paste(a, [b], .other)
    #expect(try value(b, "sharpen", "amount") == 1.25)
    #expect(abs(try value(b, "crop", "cx") - 0.2) < 1e-6)
    _ = await paste(a, [b], .crop)
    #expect(abs(try value(b, "crop", "cx") - 0.1) < 1e-6)
  }

  @Test func defaultsAndSwitchedOffArePastedToo() async throws {
    let a = try raw("A.cr2"), b = try raw("B.cr2")
    let start = try value(a, "exposure", "exposure")
    try edit(a) { $0.setEnabled(op: "sigmoid", false) }
    try edit(b) {
      $0.set(op: "exposure", field: "exposure", value: 2)
      $0.set(op: "sharpen", field: "amount", value: 1.25)
      $0.newInstance(op: "exposure", duplicate: true)
    }
    _ = await paste(a, [b])
    let s = try open(b)
    #expect(s.get(op: "exposure", field: "exposure") == start)
    #expect(s.isEnabled(op: "exposure", instance: 1) == false)
    #expect(s.isEnabled(op: "sharpen") == false && s.isEnabled(op: "sigmoid") == false)
  }

  @Test func instancesGoAlongInTheirPlace() async throws {
    let a = try raw("A.cr2"), b = try raw("B.cr2")
    let s = try open(a)
    s.newInstance(op: "exposure", duplicate: false)
    s.set(op: "exposure", instance: EditSession.newest, field: "exposure", value: -1)
    s.renameInstance(op: "exposure", instance: EditSession.newest, name: "sky")
    s.sync()
    for _ in 0..<3 { s.moveInstance(op: "exposure", instance: 1, later: true); s.sync() }
    #expect(s.save())
    _ = await paste(a, [b])
    let t = try open(b)
    #expect(t.get(op: "exposure", instance: 1, field: "exposure") == -1)
    #expect(t.modules().map(\.id) == s.modules().map(\.id))
    #expect(t.modules().first { $0.op == "exposure" && $0.instance == 1 }?.multiName == "sky")
  }

  @Test func manyAreOneStepOfUndo() async throws {
    let a = try raw("A.cr2")
    let photos = [try raw("B.cr2"), try raw("C.cr2"), try raw("D.cr2")]
    try edit(a) { $0.set(op: "exposure", field: "exposure", value: 1.5) }
    // C was edited, its last step taken back; D never opened
    try edit(photos[0]) { $0.set(op: "sharpen", field: "amount", value: 1) }
    try edit(photos[1]) { s in
      let c = s.checkpoint()
      s.setEnabled(op: "sigmoid", false)
      s.set(op: "exposure", field: "black", value: 0.01)
      s.newInstance(op: "exposure", duplicate: true)
      s.sync()
      _ = c
    }
    let marks = PhotoMarks(stars: 3, flag: .pick, labels: [.red])
    #expect(marks.write(image: photos[0]))
    let before = photos.map { rows($0) }, flags = photos.map { PhotoLibrary.path(of: $0) }
    let p = await paste(a, photos + [a])
    let after = photos.map { rows($0) }
    #expect(zip(before, after).allSatisfy { $0 != $1 })
    for photo in photos { #expect(FileManager.default.fileExists(atPath: try #require(PhotoLibrary.path(of: photo)) + ".xmp")) }
    #expect(PhotoMarks.read(image: photos[0]) == marks && flags == photos.map { PhotoLibrary.path(of: $0) })
    #expect(undo.undoActionName == "Paste Edit Settings (3 Photos)")
    undo.undo()
    await p.finished()
    #expect(photos.map { rows($0) } == before && !undo.canUndo)
    undo.redo()
    await p.finished()
    #expect(photos.map { rows($0) } == after)
    undo.undo()
    await p.finished()
    #expect(photos.map { rows($0) } == before)
    // the one never opened starts as a new one does
    #expect(try open(photos[2]).atDefaults)
  }

  @Test func theOpenPhotoIsPastedIntoThroughItsSession() async throws {
    let a = try raw("A.cr2"), b = try raw("B.cr2"), c = try raw("C.cr2")
    try edit(a) { $0.set(op: "exposure", field: "exposure", value: 1.5) }
    var s: EditSession? = try open(b)
    // not saved yet
    s!.set(op: "exposure", field: "exposure", value: 0.25)
    s!.set(op: "sharpen", field: "amount", value: 1)
    s!.sync()
    var edits: EditUndo<Int>? = steps(s!)
    let history = s!.history
    let p = pasting(.light)
    p.open = { $0 == b ? edits : nil }
    p.copy(a, nil)
    p.paste(into: [b, c], names: [:])
    await p.finished()
    #expect(p.trouble == nil)
    #expect(s!.get(op: "exposure", field: "exposure") == 1.5 && s!.get(op: "sharpen", field: "amount") == 1)
    // it renders with it
    _ = try #require(s!.render())
    undo.undo()
    await p.finished()
    #expect(s!.get(op: "exposure", field: "exposure") == 0.25)
    #expect(s!.history == history)
    undo.redo()
    await p.finished()
    #expect(s!.get(op: "exposure", field: "exposure") == 1.5)
    // left, and the other one open
    p.left(b)
    edits = nil
    s = nil
    #expect(try value(b, "exposure", "exposure") == 1.5)
    s = try open(c)
    edits = steps(s!)
    p.open = { $0 == c ? edits : nil }
    undo.undo()
    await p.finished()
    #expect(try value(b, "exposure", "exposure") == 0.25)
    let start = try value(try raw("E.cr2"), "exposure", "exposure")
    #expect(s!.get(op: "exposure", field: "exposure") == start)
    // both ways again, now that it is open
    undo.redo()
    undo.undo()
    undo.redo()
    await p.finished()
    #expect(s!.get(op: "exposure", field: "exposure") == 1.5)
    #expect(try value(b, "exposure", "exposure") == 1.5)
  }

  @Test func amongTheOpenPhotosOwnSteps() async throws {
    let a = try raw("A.cr2"), b = try raw("B.cr2")
    try edit(a) { $0.set(op: "exposure", field: "exposure", value: 1.5) }
    let s = try open(b), edits = steps(s), p = pasting(.light)
    let start = try #require(s.get(op: "exposure", field: "exposure"))
    p.open = { $0 == b ? edits : nil }
    func now() -> Double? { s.sync(); return s.get(op: "exposure", field: "exposure") }
    edits.edit("One") { s.set(op: "exposure", field: "exposure", value: 0.25) }
    p.copy(a, nil)
    p.paste(into: [b], names: [:])
    await p.finished()
    edits.edit("Two") { s.set(op: "exposure", field: "exposure", value: -1) }
    // as fast as the keys come: nothing waits for the library
    undo.undo()
    undo.undo()
    undo.undo()
    await p.finished()
    #expect(now() == start && !undo.canUndo)
    undo.redo()
    #expect(now() == 0.25)
    undo.redo()
    undo.redo()
    await p.finished()
    #expect(now() == -1 && !undo.canRedo)
    undo.undo()
    #expect(now() == 1.5)
    undo.undo()
    await p.finished()
    #expect(now() == 0.25)
    #expect(s.save())
    // undone before it was done
    p.paste(into: [b], names: [:])
    undo.undo()
    await p.finished()
    #expect(now() == 0.25)
  }

  @Test func theCopyIsOfThatMoment() async throws {
    let a = try raw("A.cr2"), b = try raw("B.cr2")
    var s: EditSession? = try open(a)
    s!.set(op: "exposure", field: "exposure", value: 1.5)
    let p = pasting()
    p.copy(a, s)
    s!.set(op: "exposure", field: "exposure", value: -2)
    s!.sync()
    s = nil
    let bin = emptyFolder("bin")
    // the copy is complete
    await until { !p.isCopying }
    _ = try PhotoRemoval.takeOut(a, to: .folder(bin))
    p.paste(into: [b], names: [:])
    await p.finished()
    #expect(try value(b, "exposure", "exposure") == 1.5)
  }

  @Test func whiteBalance() async throws {
    let a = try raw("A.cr2"), b = try raw("B.cr2")
    try edit(b) { s in
      for (f, v) in [("red", 3.0), ("green", 1), ("blue", 1.2), ("preset", 2)] { s.set(op: "temperature", field: f, value: v) }
    }
    try edit(a) { $0.set(op: "temperature", field: "preset", value: 0) }
    _ = await paste(a, [b], .whiteBalance)
    var s: EditSession! = try open(b)
    let own = try #require(s.whiteBalance()).asShot
    #expect(s.get(op: "temperature", field: "preset") == 0)
    #expect(abs(try #require(s.get(op: "temperature", field: "red")) - own[0]) < 1e-5)
    s = nil
    try edit(a) { s in
      for (f, v) in [("red", 2.5), ("green", 1), ("blue", 1.1), ("preset", 2)] { s.set(op: "temperature", field: f, value: v) }
    }
    #expect(await paste(a, [b], .whiteBalance).trouble == nil)
    s = try open(b)
    #expect(s.get(op: "temperature", field: "red") == 2.5 && s.get(op: "temperature", field: "preset") == 2)
  }

  @Test(.enabled(if: SonyFixture.present)) func aManualWhiteBalanceIsTheSameLightOnAnotherCamera() async throws {
    let a = try raw("A.cr2"), b = try raw("B.ARW", from: SonyFixture.source)
    let wb = try #require(try open(a).whiteBalance())
    let coeffs = wb.coefficients(temperature: 4000, tint: 1)
    try edit(a) { s in
      for (i, f) in ["red", "green", "blue"].enumerated() { s.set(op: "temperature", field: f, value: coeffs[i]) }
      s.set(op: "temperature", field: "preset", value: 2)
    }
    _ = await paste(a, [b], .whiteBalance)
    let s = try open(b), other = try #require(s.whiteBalance())
    let there = ["red", "green", "blue"].map { s.get(op: "temperature", field: $0) ?? 0 }
    #expect(zip(there, other.coefficients(temperature: 4000, tint: 1)).allSatisfy { abs($0 - $1) < 1e-3 })
    #expect(abs(there[0] - coeffs[0]) > 1e-3)
    _ = try #require(s.render())
  }

  @Test func aRawAndAJPEG() async throws {
    let a = try raw("A.cr2"), b = try jpeg("B.jpg"), c = try raw("C.cr2")
    let fresh = try open(b).modules().filter(\.enabled).map(\.id)
    // as it started: the JPEG stays as it started
    _ = await paste(a, [b], .all)
    #expect(try open(b).modules().filter(\.enabled).map(\.id) == fresh)
    try edit(a) {
      $0.set(op: "exposure", field: "exposure", value: 1.5)
      $0.set(op: "sigmoid", field: "middle_grey_contrast", value: 2)
      $0.set(op: "temperature", field: "red", value: 3)
      $0.setEnabled(op: "hotpixels", true)
    }
    _ = await paste(a, [b], .all)
    let s = try open(b)
    #expect(s.get(op: "exposure", field: "exposure") == 1.5)
    #expect(s.modules().filter(\.enabled).map(\.id).filter { $0 != "exposure#0" && !fresh.contains($0) }.isEmpty)
    _ = try #require(s.render())
    // and back: the raw keeps what makes a picture of it
    try edit(b) { $0.set(op: "exposure", field: "exposure", value: 0.5) }
    let own = try open(c).modules().filter(\.enabled).map(\.id)
    _ = await paste(b, [c], .all)
    let t = try open(c)
    #expect(t.get(op: "exposure", field: "exposure") == 0.5)
    #expect(t.modules().filter(\.enabled).map(\.id) == own)
    _ = try #require(t.render())
  }

  @Test func filmAndToneMapperNeverBoth() async throws {
    let a = try raw("A.cr2"), b = try raw("B.cr2")
    try edit(a) {
      $0.setEnabled(op: "sigmoid", false)
      $0.setEnabled(op: "spektrafilm", true)
    }
    func on(_ photo: Int) throws -> [Bool?] { let s = try open(photo); return [s.isEnabled(op: "spektrafilm"), s.isEnabled(op: "sigmoid")] }
    _ = await paste(a, [b], .light)
    #expect(try on(b) == [false, true])
    _ = await paste(a, [b], .film)
    #expect(try on(b) == [true, false])
    try edit(a) {
      $0.setEnabled(op: "sigmoid", true)
      $0.setEnabled(op: "spektrafilm", false)
    }
    _ = await paste(a, [b], .light)
    #expect(try on(b) == [true, false])
    _ = await paste(a, [b], .film)
    #expect(try on(b) == [false, true])
  }

  // a mask drawn in darktable
  @Test func aMaskedModuleStaysAndIsNamed() async throws {
    let a = try raw("A.cr2"), b = try raw("B.cr2")
    try edit(a) {
      $0.set(op: "exposure", field: "exposure", value: 1)
      $0.set(op: "sharpen", field: "amount", value: 1.25)
    }
    // sharpen's blending is by a drawn mask: enabled 1, mask 2
    #expect(dte_library_exec("UPDATE main.history SET blendop_params = x'03000000' || substr(blendop_params, 5) WHERE imgid = \(a) AND operation = 'sharpen'") == 0)
    #expect(dte_library_exec("UPDATE main.history SET blendop_params = CAST(blendop_params AS BLOB) WHERE imgid = \(a)") == 0)
    let before = try open(b).isEnabled(op: "sharpen")
    let p = await paste(a, [b])
    #expect(p.trouble?.leftOut.count == 1 && p.trouble?.failures.isEmpty == true)
    do {
      let s = try open(b)
      #expect(s.isEnabled(op: "sharpen") == before && s.get(op: "sharpen", field: "amount") != 1.25)
      #expect(s.get(op: "exposure", field: "exposure") == 1)
    }
    // the target's own masks come back with undo
    #expect(dte_library_exec("""
      INSERT INTO main.masks_history (imgid, num, formid, form, name, version, points, points_count, source)
      SELECT imgid, MAX(num), 1234, 1, 'circle', 6, x'0000003F0000003F0000803E0000003D', 1, zeroblob(8)
      FROM main.history WHERE imgid = \(b)
      """) == 0)
    let masked = rows(b)
    let q = await paste(try raw("C.cr2"), [b])
    #expect(rows(b) != masked)
    undo.undo()
    await q.finished()
    #expect(rows(b) == masked)
  }

  @Test func aSidecarThatCouldNotBeWrittenIsTriedAgain() async throws {
    let a = try raw("A.cr2"), b = try raw("B.cr2"), path = folder.path
    try edit(a) { $0.set(op: "exposure", field: "exposure", value: 1.5) }
    defer { chmod(path, 0o755) }
    for comesBack in [false, true] {
      let p = pasting(), real = p.writeSidecar
      p.copy(a, nil)
      chmod(path, 0o555)
      p.writeSidecar = { photo in
        if comesBack { chmod(path, 0o755) }
        return real(photo)
      }
      p.paste(into: [b], names: [b: "B.cr2"])
      await p.finished()
      #expect(p.trouble?.failures.map(\.reason) == (comesBack ? nil : ["It has the settings, but its sidecar file could not be written."]))
      chmod(path, 0o755)
      #expect(try value(b, "exposure", "exposure") == 1.5)
      undo.undo()
      await p.finished()
    }
  }

  // left with an edit the library did not take, which it still has open
  @Test func onePhotoIsUnsaved() async throws {
    let a = try raw("A.cr2"), b = try raw("B.cr2")
    let session = try open(a)
    session.set(op: "exposure", field: "exposure", value: 1.5)
    let p = pasting()
    p.prepare = { $0 != a }
    p.unsaved = { $0 == a ? session : nil }
    // it is copied as it is, not as the library has it
    p.copy(a, nil)
    p.paste(into: [b], names: [b: "B.cr2"])
    await p.finished()
    #expect(try p.trouble == nil && value(b, "exposure", "exposure") == 1.5)
    // and not pasted into, without a wait
    p.copy(b, nil)
    p.paste(into: [a], names: [a: "A.cr2"])
    await p.finished()
    #expect(p.trouble?.failures.map(\.reason) == [PasteOutcome.notSaved.reason!])
    #expect(p.trouble?.hasUnpasted == true)
  }

  @Test func oneThatCannotBeSavedStaysAsItWas() async throws {
    let a = try raw("A.cr2"), b = try raw("B.cr2"), c = try raw("C.cr2")
    try edit(a) { $0.set(op: "exposure", field: "exposure", value: 1.5) }
    try edit(b) { $0.set(op: "exposure", field: "exposure", value: 0.25) }
    let s = try open(c)
    s.set(op: "exposure", field: "exposure", value: 0.5)
    #expect(s.save())
    let copied = try #require(CopiedEdit(photo: a))
    let before = rows(b)
    let (done, kept) = EditPaste.paste(copied, .standard, into: b)
    let pasted = rows(b)
    let paste = EditPaste.Prepared(copied, .standard, into: s), place = s.checkpoint()
    paste.queue()
    // without a pause: the other suites' tests write to the library too
    dte_test_fail_commits(1)
    let refused = [EditPaste.putBack(kept, to: b, nil).outcome, paste.finish(before: place).outcome]
    dte_test_fail_commits(0)
    #expect(done == .done && refused == [.notSaved, .notSaved])
    #expect(rows(b) == pasted && s.get(op: "exposure", field: "exposure") == 0.5)
    #expect(s.save())
    #expect(EditPaste.putBack(kept, to: b, nil).outcome == .done && rows(b) == before)
    // a small one, read in no time
    let d = try jpeg("D.jpg"), own = rows(d)
    dte_test_fail_commits(1)
    let again = EditPaste.paste(copied, .standard, into: d)
    dte_test_fail_commits(0)
    #expect(again.outcome == .notSaved && again.kept == 0 && rows(d) == own)
    #expect(EditPaste.paste(copied, .standard, into: d).outcome == .done)
    #expect(try value(b, "exposure", "exposure") == 0.25)
    // gone from the disk
    try FileManager.default.removeItem(atPath: try #require(PhotoLibrary.path(of: b)))
    Fixture.engine.forget(photo: b)
    let p = pasting()
    p.copy(a, nil)
    p.paste(into: [b], names: [b: "B.cr2"])
    await p.finished()
    #expect(p.trouble?.summary == "“B.cr2”: It can’t be read." && !undo.canUndo)
    #expect(rows(b) == before)
  }

  @Test func stoppedHalfWay() async throws {
    let a = try raw("A.cr2"), photos = try (0..<4).map { try raw("S\($0).cr2") }
    try edit(a) { $0.set(op: "exposure", field: "exposure", value: 1.5) }
    let before = photos.map { rows($0) }
    let p = pasting()
    var done: [Int] = []
    p.onChange = { photo in
      done.append(photo)
      if done.count == 2 { p.stop() }
    }
    p.copy(a, nil)
    p.paste(into: photos, names: [:])
    await p.finished()
    #expect(done == Array(photos[..<2]) && rows(photos[2]) == before[2] && rows(photos[3]) == before[3])
    undo.undo()
    await p.finished()
    #expect(photos.map { rows($0) } == before)
  }
}
