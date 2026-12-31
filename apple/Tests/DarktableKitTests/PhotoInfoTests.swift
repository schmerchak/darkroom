import CDTEngine
import CryptoKit
import Foundation
import Testing
@testable import DarktableKit

struct PhotoInfoTests {
  func info(_ json: String, path: String = "/tmp/a folder/photo.ARW") throws -> PhotoInfo {
    PhotoInfo(try JSONDecoder().decode(PhotoInfo.Read.self, from: Data(json.utf8)), path: path)
  }

  @Test func valuesAsLightroomWritesThem() throws {
    let i = try info("""
      {"maker":"Sony","camera":"ILCE-7CM2","iso":100,"focalLength":40,"aperture":2.5,"shutter":0.00025,
       "width":7008,"height":4672,"bias":0.7,"captured":"2026:12:20 09:05:15","texts":[],"tags":[]}
      """)
    #expect(i.camera == "Sony ILCE-7CM2" && i.pixels == "7008 × 4672" && i.fileType == "ARW")
    #expect(i.summary.map(\.label) == ["Focal length", "Shutter speed", "Aperture", "ISO"])
    #expect(i.summary.map(\.value) == ["40 mm", "1/4000 s", "f/2.5", "100"])
    #expect(i.more(locale: Locale(identifier: "en_US")).first == .init(label: "Exposure bias", value: "+0.7 EV"))
  }

  @Test func whatCannotBeReadStillHasItsFile() {
    for data in [nil, Data("{}".utf8), Data("[".utf8)] {
      let i = PhotoInfo(json: data, path: "/tmp/a folder/photo.ARW")
      #expect(i.fileName == "photo.ARW" && i.fileType == "ARW" && i.camera == nil)
    }
  }

  @Test func theMakerIsNamedOnce() throws {
    #expect(try info(#"{"maker":"Canon","camera":"Canon EOS 5D","texts":[],"tags":[]}"#).camera == "Canon EOS 5D")
    #expect(try info(#"{"maker":"Canon","texts":[],"tags":[]}"#).camera == "Canon")
  }

  @Test func whatIsNotKnownHasNoRow() throws {
    let i = try info(#"{"texts":[],"tags":[]}"#)
    #expect(i.summary.isEmpty && i.camera == nil && i.lens == nil && i.pixels == nil && i.location == nil)
    #expect(i.captured() == nil)
    #expect(i.more().map(\.label) == ["Folder"])
  }

  // the camera's clock, whatever zone the Mac is in
  @Test func theCaptureTimeIsTheCamerasOwn() throws {
    let i = try info(#"{"captured":"2026:12:20 09:05:15","texts":[],"tags":[]}"#)
    let text = try #require(i.captured(locale: Locale(identifier: "en_GB")))
    #expect(text.contains("20 December 2026") && text.contains("9:05:15"))
  }

  @Test func aPlaceInDegreesMinutesAndSeconds() throws {
    let i = try info(#"{"latitude":41.99999,"longitude":-2.5,"texts":[],"tags":[]}"#)
    let text = try #require(i.location)
    #expect(text.hasPrefix("42° 0′ 0") && text.hasSuffix("W") && text.contains("N, 2° 30′"))
  }

  @Test func editingAFieldAndTags() throws {
    var i = try info(#"{"texts":[{"key":"Xmp.dc.title","name":"title","value":"a"}],"tags":["b"]}"#)
    i[.title] = "x"
    i[.caption] = "y"
    #expect(i[.title] == "x" && i[.caption] == "y")
    i[.title] = ""
    #expect(i[.title].isEmpty)
    i.setTag("a", attached: true)
    i.setTag("a", attached: true)
    #expect(i.tags == ["a", "b"])
    i.setTag("b", attached: false)
    #expect(i.tags == ["a"])
  }

  @Test func onlyACaptionKeepsLineBreaks() {
    #expect(PhotoInfo.Field.caption.cleaned(" a\r\nb\n") == "a\nb")
    #expect(PhotoInfo.Field.title.cleaned(" a\r\nb\n") == "a b")
    #expect(PhotoInfo.Field.caption.cleaned("a\u{2028}b\u{1}\n\nc\td 👩‍👩‍👧") == "a\nb\n\nc\td 👩‍👩‍👧")
  }

  @Test func typedTags() {
    #expect(Tag.parse(" one, two ,,one") == ["one", "two"])
    #expect(Tag.parse("places | Spain || Vic|") == ["places|Spain|Vic"])
    #expect(Tag.parse("darktable|picked, Darktable|x").isEmpty)
    #expect(Tag.parse("DOG", known: ["Dog", "cat"]) == ["Dog"])
    #expect(Tag.parse("dog", known: ["Dog", "dog"]) == ["dog"])
    #expect(Tag.parse(String(repeating: "é", count: 600)).isEmpty)
  }

  @Test func completingATag() {
    let known = ["places|Spain", "spaniel", "dog", "café"]
    #expect(Tag.completions(of: "spa", known: known, attached: []) == ["places|Spain", "spaniel"])
    #expect(Tag.completions(of: "spa", known: known, attached: ["spaniel"]) == ["places|Spain"])
    #expect(Tag.completions(of: "cafe", known: known, attached: []) == ["café"])
    #expect(Tag.completions(of: "sp", known: ["a", "spa", "spb", "x|spc", "spd"], attached: ["spa"], limit: 2) == ["spb", "x|spc"])
    #expect(Tag.completions(of: " ", known: known, attached: []).isEmpty)
  }

  // a write that fails is tried again, but not over a later one
  @Test func aFailedWriteIsTriedAgain() {
    final class Log: @unchecked Sendable { var tried: [MetadataChange] = []; var fails = true }
    let log = Log()
    let writer = MetadataWriter(pauses: []) { log.tried.append($0); return log.fails ? .failed : .whole }
    writer.set(.text(.title, "a"))
    writer.set(.text(.title, "b"))
    writer.flush()
    log.tried = []
    log.fails = false
    writer.flush()
    #expect(log.tried == [.text(.title, "b")])
    writer.flush()
    #expect(log.tried.count == 1)
  }
}

@Suite(.serialized) @MainActor
struct MetadataTests {
  func open(_ path: String) throws -> EditSession { try #require(Fixture.engine.open(path: path)) }

  func digest(_ path: String) throws -> SHA256Digest { SHA256.hash(data: try Data(contentsOf: URL(filePath: path))) }

  func xmp(_ path: String) throws -> String { try String(contentsOfFile: path + ".xmp", encoding: .utf8) }

  @Test func readsHowThePhotoWasTaken() throws {
    let path = Fixture.raw
    let i = try open(path).photoInfo(path: path)
    #expect(i.camera?.contains("Canon") == true)
    #expect(i.pixels != nil && i.captured() != nil && !i.summary.isEmpty && i.fileSize != nil)
    #expect(i.tags.isEmpty)
  }

  nonisolated static let texts = ["Vic, Osona", "Año nuevo: çà et là", "dog 🐕‍🦺 and 👩‍👩‍👧", "one\ntwo\n\nthree",
                      #"she said "hi" & <left>; it's 'ok'"#, "100 % \\ | #1"]

  // opening by path reads the sidecar over the library, so what comes back
  // has been through both
  @Test(arguments: texts) func aTextComesBackFromTheSidecar(text: String) throws {
    let path = Fixture.raw
    let before = try digest(path)
    do {
      let s = try open(path)
      for field in PhotoInfo.Field.allCases { #expect(s.write(.text(field, text))) }
      #expect(s.photoInfo(path: path)[.caption] == text)
    }
    let i = try open(path).photoInfo(path: path)
    for field in PhotoInfo.Field.allCases { #expect(i[field] == text, "\(field)") }
    #expect(try digest(path) == before)
  }

  @Test func charactersXMLCannotHoldAreDropped() throws {
    let path = Fixture.raw
    #expect(try open(path).write(.text(.caption, "a\u{1}b\u{b}c\r\nd\u{7f}")))
    #expect(try open(path).photoInfo(path: path)[.caption] == "abc\nd")
  }

  @Test func anEmptyTextRemovesTheField() throws {
    let path = Fixture.raw
    let s = try open(path)
    #expect(s.write(.text(.title, "a")) && s.write(.text(.creator, "b")))
    #expect(s.write(.text(.title, "")))
    let i = try open(path).photoInfo(path: path)
    #expect(i[.title].isEmpty && i[.creator] == "b")
  }

  @Test func anUnknownFieldIsRefused() throws {
    let s = try open(Fixture.raw)
    #expect(dte_set(s, "Xmp.dc.nothing") == -1)
    #expect(dte_set(s, "Xmp.darktable.image_id") == -1)
  }

  @Test func tagsComeBackFromTheSidecar() throws {
    let path = Fixture.raw
    let tags = ["places|Spain|Vic", "año", "dog 🐕", #"a "quoted" & <b>"#]
    do {
      let s = try open(path)
      for t in tags { #expect(s.write(.tag(t, attached: true))) }
      #expect(s.write(.tag("dropped", attached: true)) && s.write(.tag("dropped", attached: false)))
    }
    #expect(Set(try open(path).photoInfo(path: path).tags) == Set(tags))
    #expect(Set(EditSession.libraryTags()).isSuperset(of: tags))
    #expect(!EditSession.libraryTags().contains { $0.hasPrefix("darktable|") })
  }

  @Test func tagsDarktableCannotKeepAreRefused() throws {
    let s = try open(Fixture.raw)
    for t in ["", " ", "a,b", "darktable|picked", String(repeating: "a", count: 1001)] {
      #expect(!s.write(.tag(t, attached: true)), "\(t.prefix(20))")
    }
  }

  // written by darktable, with fields and tags of its own in it, and a
  // field no application here knows
  @Test func whatTheSidecarHeldStays() throws {
    let path = Fixture.raw
    let sidecar = """
      <?xml version="1.0" encoding="UTF-8"?>
      <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4"
       xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:lr="http://ns.adobe.com/lightroom/1.0/"
       xmlns:acdsee="http://ns.acdsee.com/iptc/1.0/" acdsee:notes="a note"
       xmlns:other="http://example.com/other/" other:note="kept">
      <dc:title><rdf:Alt><rdf:li xml:lang="x-default">old title</rdf:li></rdf:Alt></dc:title>
      <dc:publisher><rdf:Bag><rdf:li>a publisher</rdf:li></rdf:Bag></dc:publisher>
      <dc:subject><rdf:Bag><rdf:li>animals</rdf:li><rdf:li>dog</rdf:li><rdf:li>plain</rdf:li></rdf:Bag></dc:subject>
      <lr:hierarchicalSubject><rdf:Bag><rdf:li>animals|dog</rdf:li><rdf:li>plain</rdf:li></rdf:Bag></lr:hierarchicalSubject>
      </rdf:Description></rdf:RDF></x:xmpmeta>
      """
    try sidecar.write(toFile: path + ".xmp", atomically: true, encoding: .utf8)
    do {
      let s = try open(path)
      let i = s.photoInfo(path: path)
      #expect(i[.title] == "old title" && Set(i.tags) == ["animals|dog", "plain"])
      #expect(s.write(.text(.caption, "new")) && s.write(.tag("added", attached: true)))
      #expect(s.write(.tag("plain", attached: false)))
    }
    let i = try open(path).photoInfo(path: path)
    #expect(i[.title] == "old title" && i[.caption] == "new")
    #expect(Set(i.tags) == ["animals|dog", "added"])
    let rest = i.more().map(\.value)
    #expect(rest.contains("a note") && rest.contains("a publisher"))
    let text = try xmp(path)
    #expect(text.contains(#"other:note="kept""#) && text.contains(#"xmp:Rating="4""#))
  }

  // an edit and a text, whichever is written last, are both kept
  @Test func anEditStaysBesideTheText() throws {
    let path = Fixture.raw
    do {
      let s = try open(path)
      #expect(s.set(op: "exposure", field: "exposure", value: 1.5))
      #expect(s.write(.text(.title, "a")))
      #expect(s.save())
      #expect(s.write(.text(.caption, "b")))
    }
    let s = try open(path)
    let i = s.photoInfo(path: path)
    #expect(s.get(op: "exposure", field: "exposure") == 1.5 && i[.title] == "a" && i[.caption] == "b")
  }

  // the library has it; the sidecar is written with the next save
  @Test func aSidecarThatCannotBeWrittenIsTriedAgain() throws {
    let folder = Fixture.scratch.appending(path: "locked-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appending(path: "a.cr2").path
    try FileManager.default.copyItem(atPath: Fixture.raw, toPath: path)
    let s = try open(path)
    let writer = MetadataWriter(session: s)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    writer.set(.text(.title, "a"))
    writer.flush()
    #expect(!FileManager.default.fileExists(atPath: path + ".xmp"))
    #expect(s.photoInfo(path: path)[.title] == "a")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    writer.flush()
    #expect(try xmp(path).contains("<rdf:li xml:lang=\"x-default\">a</rdf:li>"))
  }
}

private func dte_set(_ s: EditSession, _ key: String) -> Int32 { dte_session_set_text_field(s.handle, key, "x") }

/// what is typed in the Info pane, and where it goes
@MainActor struct PhotoDetailsTests {
  final class Written: @unchecked Sendable { var changes: [MetadataChange] = [] }
  let details = PhotoDetails()
  let written = Written()
  let writer: MetadataWriter
  let undo = UndoManager()

  init() {
    writer = MetadataWriter { [written] in written.changes.append($0); return .whole }
    undo.groupsByEvent = false
    details.undoManager = undo
    _ = details.open(PhotoInfo(), writer: writer)
  }

  var changes: [MetadataChange] { writer.flush(); return written.changes }

  @Test func aTextIsWrittenOnceItIsDone() {
    details.type("a", in: .title)
    details.type("ab ", in: .title)
    #expect(details.text(.title) == "ab " && changes.isEmpty)
    details.commit(.title)
    #expect(details.photo[.title] == "ab" && details.text(.title) == "ab")
    details.commit(.title)
    #expect(changes == [.text(.title, "ab")])
  }

  @Test func anUntouchedOrRestoredTextIsNotWritten() {
    details.type("", in: .title)
    details.commit(.title)
    details.type("a", in: .title)
    details.revert(.title)
    details.commit(.title)
    details.type("a", in: .title)
    details.type("", in: .title)
    details.commit(.title)
    #expect(changes.isEmpty && !undo.canUndo)
  }

  // typed for one photo, and another opened: it is the first one's
  @Test func aHalfTypedTextGoesToItsOwnPhoto() {
    details.type("a", in: .title)
    let other = Written()
    let old = details.open(PhotoInfo(), writer: MetadataWriter { other.changes.append($0); return .whole })
    #expect(old === writer && changes == [.text(.title, "a")])
    #expect(details.text(.title).isEmpty && other.changes.isEmpty && !undo.canUndo)
  }

  // as the app is left: written, but still being typed
  @Test func whatIsBeingTypedIsWrittenAhead() {
    details.type("a", in: .title)
    details.saveDrafts()
    #expect(changes == [.text(.title, "a")] && !undo.canUndo)
    #expect(details.text(.title) == "a" && details.photo[.title].isEmpty)
    details.revert(.title)
    #expect(changes == [.text(.title, "a"), .text(.title, "")])
  }

  @Test func eachTextIsAStepOfUndo() {
    for text in ["a", "b"] {
      details.type(text, in: .caption)
      details.commit(.caption)
    }
    #expect(undo.undoActionName == "Caption")
    undo.undo()
    #expect(details.photo[.caption] == "a")
    undo.undo()
    #expect(details.photo[.caption].isEmpty && !undo.canUndo)
    undo.redo()
    #expect(details.text(.caption) == "a")
    #expect(changes == ["a", "b", "a", "", "a"].map { .text(.caption, $0) })
  }

  @Test func typedTagsAreAddedOnce() {
    details.libraryTags = ["Dog", "places|Spain"]
    details.typedTag = "dog, new,"
    details.addTypedTags()
    #expect(details.typedTag.isEmpty && details.photo.tags == ["Dog", "new"])
    #expect(details.libraryTags.contains("new"))
    details.typedTag = "DOG"
    details.addTypedTags()
    #expect(changes == [.tag("Dog", attached: true), .tag("new", attached: true)])
    #expect(undo.undoActionName == "Add Tag")
    undo.undo()
    #expect(details.photo.tags == ["Dog"])
    details.remove(tag: "Dog")
    #expect(details.photo.tags.isEmpty)
    undo.undo()
    #expect(details.photo.tags == ["Dog"] && undo.redoActionName == "Remove Tag")
  }

  @Test func aHalfTypedTagGoesToItsOwnPhoto() {
    details.typedTag = "half"
    details.saveDrafts()
    #expect(changes.isEmpty)
    _ = details.open(PhotoInfo(), writer: MetadataWriter { _ in .whole })
    #expect(changes == [.tag("half", attached: true)] && details.typedTag.isEmpty && details.photo.tags.isEmpty)
  }

  @Test func aTagTypedOnceThePhotoWasLeftIsNotLost() {
    _ = details.close()
    details.typedTag = "late"
    details.addTypedTags()
    #expect(details.typedTag == "late" && !details.libraryTags.contains("late") && changes.isEmpty)
  }
}
