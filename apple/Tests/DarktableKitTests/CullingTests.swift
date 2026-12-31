import Foundation
import Testing
@testable import DarktableKit

/// flags given one after another as the window goes on by itself, and undo
/// back over the photos they were given to
@MainActor struct CullingTests {
  /// what the library holds. its reads and writes wait while it is shut
  final class Library: @unchecked Sendable {
    let gate = NSLock(), lock = NSLock()
    private var held: [Int: PhotoMarks]
    init(_ photos: ClosedRange<Int>) { held = Dictionary(uniqueKeysWithValues: photos.map { ($0, PhotoMarks()) }) }
    subscript(photo: Int) -> PhotoMarks? {
      get { lock.withLock { held[photo] } }
      set { lock.withLock { held[photo] = newValue } }
    }
    func shut() { gate.lock() }
    func open() { gate.unlock() }
    func flags(_ photos: ClosedRange<Int>) -> String {
      photos.map { photo in
        switch self[photo]?.flag {
        case .pick?: "z"
        case .reject?: "x"
        case PhotoFlag.none?: "-"
        case nil: " "
        }
      }.joined()
    }
  }

  /// the photos listed: those `lists` says
  final class List {
    var photos = PhotoList((1...6).map { made($0) })
    var lists: (PhotoMarks) -> Bool = { _ in true }
  }

  let library = Library(1...6), undo = UndoManager(), list = List()
  let marks: CurrentMarks

  init() {
    marks = CurrentMarks(writer: LibraryWriter { [library] c in
      library.gate.withLock { if library[c.image] != nil { library[c.image] = c.marks } }
      return .whole
    }, read: { [library] photo in library.gate.withLock { library[photo] } })
    undo.groupsByEvent = false
    marks.undoManager = undo
    marks.tellsChanges = true
    // the worst case: the list is read again as soon as a mark is given
    marks.onChange = { [list] all in
      for (photo, given) in all {
      list.photos.set(given, of: photo)
      list.photos = PhotoList(list.photos.photos.filter { list.lists($0.marks) }, after: list.photos)
      }
    }
    marks.goTo = { [unowned marks] in marks.show($0, expected: PhotoMarks()) }
    marks.show(1, expected: PhotoMarks())
  }

  func give(_ flag: PhotoFlag, advance: Bool = true) {
    marks.cull(flag, advance: advance, next: { list.photos.photo(from: marks.image, by: 1) },
               open: { marks.show($0.id, expected: $0.marks) })
  }
  @Test func aPickAndARejectGoOnAndTheLastPhotoStays() async {
    give(.pick)
    #expect(marks.image == 2 && marks.marks == PhotoMarks())
    give(.none)
    #expect(marks.image == 2)
    give(.reject)
    // the flag it has already
    marks.show(1, expected: PhotoMarks())
    give(.pick)
    #expect(marks.image == 2)
    for _ in 0..<8 { give(.pick) }
    #expect(marks.image == 6 && marks.marks.flag == .pick)
    await marks.settle()
    #expect(library.flags(1...6) == "zzzzzz")
  }

  @Test func withTheOptionOffItStays() {
    give(.pick, advance: false)
    give(.reject, advance: false)
    #expect(marks.image == 1 && marks.marks.flag == .reject)
  }

  // the photo is off the list by the time the next is opened
  @Test func aListThatLosesThePhotoSkipsNone() async {
    list.lists = { $0.flag == .none }
    var seen: [Int] = []
    for _ in 1...6 {
      seen.append(marks.image ?? 0)
      give(.reject)
    }
    #expect(seen == [1, 2, 3, 4, 5, 6] && list.photos.photos.isEmpty && marks.image == 6)
    await marks.settle()
    #expect(library.flags(1...6) == "xxxxxx")
    undo.undo()
    undo.undo()
    #expect(marks.image == 5)
  }

  // from the context menu of a photo that is not selected
  @Test func aMarkForAnotherPhotoLeavesTheSelected() async {
    marks.listed = { [list] photo in list.photos.place(of: photo).map { list.photos.photos[$0].marks } }
    marks.show(2, expected: PhotoMarks())
    marks.others = [2, 3]
    marks.set(.pick, only: 5)
    marks.rate(4, only: 5)
    #expect(marks.image == 2 && marks.others == [2, 3] && marks.marks == PhotoMarks())
    await marks.settle()
    #expect(library.flags(1...6) == "----z-" && library[5]?.stars == 4)
    // the selected ones still go together
    marks.set(.pick)
    await marks.settle()
    #expect(library.flags(1...6) == "-zz-z-")
    for _ in 0..<3 { undo.undo() }
    await marks.settle()
    #expect(library.flags(1...6) == "------" && library[5]?.stars == 0)
    // and with none
    marks.show(PhotoMarks(), of: nil)
    marks.set(.red, only: 6)
    await marks.settle()
    #expect(library[6]?.label == .red && marks.image == nil)
  }

  @Test func theBadgeTellsOfThePhotoLeft() {
    give(.reject)
    #expect(marks.image == 2 && marks.badge?.content == .flag(.reject))
    // a step by the arrow keys tells nothing
    marks.show(3, expected: PhotoMarks())
    #expect(marks.badge == nil)
    undo.undo()
    #expect(marks.image == 1 && marks.badge?.content == .flag(.none))
  }

  // shut: nothing was read yet when they are given and taken back
  @Test(arguments: [false, true]) func undoAndRedoGoToThePhoto(shut: Bool) async {
    library[2] = PhotoMarks(stars: 3, flag: .pick, labels: [.red])
    if shut { library.shut() }
    give(.pick)
    marks.rate(4)
    give(.reject)
    give(.reject)
    #expect(marks.image == 4 && undo.undoActionName == "Reject")
    undo.undo()
    #expect(marks.image == 3 && marks.marks.flag == .none)
    undo.undo()
    #expect(marks.image == 2 && undo.undoActionName == "Rating")
    undo.redo()
    #expect(marks.image == 2 && marks.marks.flag == .reject)
    undo.undo()
    undo.undo()
    undo.undo()
    #expect(marks.image == 1 && !undo.canUndo)
    if shut { library.open() }
    await marks.settle()
    #expect(library.flags(1...3) == "-z-")
    #expect(library[2] == PhotoMarks(stars: 3, flag: .pick, labels: [.red]))
    while undo.canRedo { undo.redo() }
    await marks.settle()
    #expect(marks.image == 3 && library.flags(1...3) == "zxx" && library[2]?.stars == 4)
  }

  // keys come faster than anything is read or written
  @Test func marksAtSpeedLandWhereTheyWereGiven() async {
    library.shut()
    for flag in [PhotoFlag.pick, .reject, .reject, .pick] { give(flag) }
    undo.undo()
    give(.reject)
    marks.rate(2)
    library.open()
    await marks.settle()
    #expect(library.flags(1...6) == "zxxx--" && library[5]?.stars == 2)
  }

  /// as a title typed and left by a click on another photo
  @Test func aStepForgottenInTheEventThatMadeItLeavesNone() {
    let photo = NSObject()
    give(.pick)
    undo.beginUndoGrouping()
    undo.beginUndoGrouping()
    undo.registerUndo(withTarget: photo) { _ in }
    undo.setActionName("Title")
    undo.endUndoGrouping()
    undo.forget(photo)
    undo.endUndoGrouping()
    #expect(undo.undoActionName == "Pick")
    undo.undo()
    #expect(!undo.canUndo && marks.image == 1 && marks.marks.flag == .none)
  }

  @Test func aPhotoGoneFromTheLibraryStopsNothing() async {
    give(.pick)
    give(.pick)
    marks.rate(1)
    await marks.settle()
    library[2] = nil
    undo.undo()
    undo.undo()
    await marks.settle()
    #expect(marks.image == nil && marks.marks == PhotoMarks())
    while undo.canUndo { undo.undo() }
    await marks.settle()
    #expect(marks.image == 1 && library.flags(1...3) == "- -")
  }
}

/// marks and edits on one window's undo stack
@Suite(.serialized) @MainActor struct CullingUndoTests {
  // as the window does it: a photo's edits cannot be undone once it is left,
  // its marks can
  @Test func aMarksUndoTakesBackNoEditNorTheOtherWayAround() throws {
    let manager = UndoManager()
    manager.groupsByEvent = false
    var held: [Int: PhotoMarks] = [:], value = 0.0
    let marks = CurrentMarks(writer: LibraryWriter { _ in .whole }, read: { _ in PhotoMarks() })
    marks.undoManager = manager
    marks.onChange = { held.merge($0) { $1 } }
    let sessions = try (0..<2).map { _ in try #require(Fixture.engine.open(path: Fixture.raw)) }
    var edit: EditUndo<Double>?
    func open(_ photo: Int) {
      edit?.forget()
      marks.show(held[photo] ?? PhotoMarks(), of: photo)
      value = 0
      edit = EditUndo(session: sessions[photo], capture: { value }, apply: { value = $0 })
      edit?.undoManager = manager
    }
    func change(_ to: Double) { edit?.edit("Exposure") { value = to; return true } }
    marks.goTo = open
    open(0)
    change(1)
    marks.set(.pick)
    change(2)
    open(1)
    #expect(manager.undoActionName == "Pick")
    change(3)
    marks.set(.reject)
    change(4)
    manager.undo()
    #expect(value == 3 && marks.image == 1 && marks.marks.flag == .reject)
    manager.undo()
    #expect(value == 3 && marks.marks.flag == .none)
    manager.undo()
    #expect(value == 0 && marks.image == 1 && held[0]?.flag == .pick)
    // the other photo's: this one's edits are gone with it
    manager.undo()
    #expect(marks.image == 0 && marks.marks.flag == .none && !manager.canUndo && manager.redoActionName == "Pick")
    manager.redo()
    #expect(marks.image == 0 && marks.marks.flag == .pick && value == 0)
    manager.redo()
    #expect(marks.image == 1 && marks.marks.flag == .reject && value == 0)
    #expect(!manager.canRedo, "\(manager.redoActionName)")
    // crop mode's steps are registered apart
    edit?.beginTask()
    change(5)
    #expect(manager.undoActionName == "Exposure")
    open(0)
    #expect(manager.undoActionName == "Reject")
  }
}

private func made(_ id: Int) -> LibraryPhoto {
  LibraryPhoto(id: id, folder: 1, name: "P\(id).ARW", version: 0, marks: PhotoMarks(), isEdited: false, captured: nil, added: nil)
}
