import Foundation
import Testing
@testable import DarktableKit

@Suite(.serialized) @MainActor
struct SaveTests {
  func historyEnd(_ path: String) throws -> Int {
    let xmp = try String(contentsOfFile: path + ".xmp", encoding: .utf8)
    let range = try #require(xmp.range(of: #"darktable:history_end="(\d+)""#, options: .regularExpression))
    return Int(xmp[range].filter(\.isNumber))!
  }

  // the edit is queued and never rendered: a quit right after a drag
  @Test func savingKeepsAQueuedEdit() throws {
    let path = Fixture.raw
    let s = try #require(Fixture.engine.open(path: path))
    #expect(s.set(op: "exposure", field: "exposure", value: 1.5))
    #expect(s.save())
    #expect(try historyEnd(path) > 0)
    let reopened = try #require(Fixture.engine.open(path: path))
    #expect(reopened.get(op: "exposure", field: "exposure") == 1.5)
    // still open, it keeps the edit for its next render
    #expect(s.get(op: "exposure", field: "exposure") == 1.5)
  }

  @Test func closingSavesAQueuedEdit() throws {
    let path = Fixture.raw
    do {
      let s = try #require(Fixture.engine.open(path: path))
      #expect(s.set(op: "exposure", field: "exposure", value: -0.5))
    }
    let reopened = try #require(Fixture.engine.open(path: path))
    #expect(reopened.get(op: "exposure", field: "exposure") == -0.5)
  }

  func sidecar(_ path: String) -> Data? { FileManager.default.contents(atPath: path + ".xmp") }

  @Test func anImageOnlyOpenedGetsNoSidecar() throws {
    let path = Fixture.raw
    do {
      let s = try #require(Fixture.engine.open(path: path))
      s.setViewport(width: 200, height: 200)
      _ = s.render()
      #expect(s.save())
    }
    #expect(sidecar(path) == nil)
    // nor on a second open, from the library
    do { _ = try #require(Fixture.engine.open(path: path)) }
    #expect(sidecar(path) == nil)
  }

  // darktable's "after edit" deletes the sidecar of an unedited image, and
  // with it a rating another application gave
  @Test func openingKeepsASidecarWithoutAnEdit() throws {
    let path = Fixture.raw
    let xmp = """
      <?xml version="1.0" encoding="UTF-8"?>
      <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4"
       xmlns:other="http://example.com/other/" other:note="kept"/></rdf:RDF></x:xmpmeta>
      """
    try xmp.write(toFile: path + ".xmp", atomically: true, encoding: .utf8)
    let s = try #require(Fixture.engine.open(path: path))
    #expect(String(decoding: sidecar(path) ?? Data(), as: UTF8.self).contains("Rating=\"4\""))
    #expect(s.set(op: "exposure", field: "exposure", value: 1.25))
    #expect(s.save())
    let saved = String(decoding: sidecar(path) ?? Data(), as: UTF8.self)
    #expect(saved.contains("Rating=\"4\"") && saved.contains("kept") && saved.contains("history_end"))
  }

  @Test func savingAgainWritesNothingUntilAChange() throws {
    let path = Fixture.raw
    let s = try #require(Fixture.engine.open(path: path))
    #expect(s.set(op: "exposure", field: "exposure", value: 1.5))
    #expect(s.save())
    // gone, a save that writes would bring it back
    try FileManager.default.removeItem(atPath: path + ".xmp")
    #expect(s.save())
    #expect(sidecar(path) == nil)
    #expect(s.set(op: "exposure", field: "exposure", value: 1.75))
    #expect(s.save())
    #expect(sidecar(path) != nil)
  }

  @Test func anUndoneEditIsSavedAsItStands() throws {
    let path = Fixture.raw
    let s = try #require(Fixture.engine.open(path: path))
    #expect(s.set(op: "exposure", field: "exposure", value: 1.5))
    let first = s.checkpoint()
    #expect(s.set(op: "exposure", field: "exposure", value: 2.5))
    #expect(s.save())
    s.restore(first)
    #expect(s.save())
    let reopened = try #require(Fixture.engine.open(path: path))
    #expect(reopened.get(op: "exposure", field: "exposure") == 1.5)
  }

  // the reset writes the library itself: the edit before it, saved once,
  // is not there any more when undo brings it back
  @Test func anUndoneResetIsSavedAgain() throws {
    let path = Fixture.raw
    let s = try #require(Fixture.engine.open(path: path))
    #expect(s.set(op: "exposure", field: "exposure", value: 1.5))
    #expect(s.save())
    let before = s.checkpoint()
    #expect(s.discardHistory())
    s.sync()
    s.restore(before)
    #expect(s.save())
    let reopened = try #require(Fixture.engine.open(path: path))
    #expect(reopened.get(op: "exposure", field: "exposure") == 1.5)
  }

  // crop mode: what the crop changed stays out until it is done
  @Test func savingACheckpointLeavesOutWhatChangedSince() throws {
    let path = Fixture.raw
    let s = try #require(Fixture.engine.open(path: path))
    #expect(s.set(op: "exposure", field: "exposure", value: 1.5))
    let start = s.checkpoint()
    #expect(s.set(op: "crop", field: "cx", value: 0.25))
    #expect(s.save(at: start))
    do {
      let reopened = try #require(Fixture.engine.open(path: path))
      #expect(reopened.get(op: "exposure", field: "exposure") == 1.5)
      #expect(reopened.get(op: "crop", field: "cx") == 0)
    }
    #expect(s.get(op: "crop", field: "cx") == 0.25)
    #expect(s.save())
    let reopened = try #require(Fixture.engine.open(path: path))
    #expect(reopened.get(op: "crop", field: "cx") == 0.25)
  }

  // a read-only folder: the sidecar there was stays whole, and the next
  // save writes it
  @Test func aFailedSaveIsToldAndTriedAgain() throws {
    let folder = Fixture.scratch.appending(path: "locked-\(UUID().uuidString)")
    let files = FileManager.default
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appending(path: "a.cr2").path
    try files.copyItem(atPath: Fixture.raw, toPath: path)
    let s = try #require(Fixture.engine.open(path: path))
    #expect(s.set(op: "exposure", field: "exposure", value: 1.5))
    #expect(s.save())
    let before = sidecar(path)
    try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    #expect(s.set(op: "exposure", field: "exposure", value: 2))
    #expect(!s.save())
    #expect(sidecar(path) == before)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    #expect(s.save())
    #expect(sidecar(path) != before)
    #expect(try files.contentsOfDirectory(atPath: folder.path).sorted() == ["a.cr2", "a.cr2.xmp"])
  }

  // passes and edits go on while it writes
  @Test func savesBesideRendersKeepTheLastEdit() async throws {
    let path = Fixture.raw
    let s = try #require(Fixture.engine.open(path: path))
    s.setViewport(width: 300, height: 200)
    let saver = Task.detached { for _ in 0..<40 { s.save() } }
    let renderer = Task.detached { for _ in 0..<20 { _ = s.render() } }
    for i in 0..<200 {
      #expect(s.set(op: "exposure", field: "exposure", value: Double(i) / 100))
      try await Task.sleep(for: .milliseconds(2))
    }
    await saver.value
    await renderer.value
    #expect(s.save())
    let reopened = try #require(Fixture.engine.open(path: path))
    #expect(reopened.get(op: "exposure", field: "exposure").map { abs($0 - 1.99) < 1e-6 } == true)
  }

  // an edit, then another image at once: the first one's autosave and
  // close write on workers while the second is imported, edited and saved,
  // all through darktable's one connection to the library
  @Test func aSwitchRightAfterAnEditKeepsBothImagesEdits() async throws {
    let engine = Fixture.engine
    for round in 1...8 {
      let paths = (Fixture.raw, Fixture.raw)
      let value = Double(round) / 4
      var first = engine.open(path: paths.0)
      // a longer history: the write takes longer
      for _ in 0..<40 { _ = first?.newInstance(op: "exposure", duplicate: false) }
      #expect(first?.set(op: "exposure", field: "exposure", value: value) == true)
      let writing = Task.detached { [first] in
        for i in 0..<4 {
          #expect(first?.set(op: "exposure", field: "black", value: Double(i) / 1000) == true)
          #expect(first?.save() == true)
        }
      }
      first = nil
      let second = try #require(await Task.detached { engine.open(path: paths.1) }.value)
      for i in 0..<4 {
        #expect(second.set(op: "exposure", field: "exposure", value: value + Double(i)))
        #expect(await Task.detached { second.save() }.value)
      }
      await writing.value
      #expect(try #require(engine.open(path: paths.0)).get(op: "exposure", field: "exposure") == value)
      #expect(try #require(engine.open(path: paths.1)).get(op: "exposure", field: "exposure") == value + 3)
    }
  }
}
