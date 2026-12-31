import Foundation
import Synchronization
import Testing
@testable import DarktableKit

/// the command, its undo and what it tells, over a made-up library
@MainActor struct PhotoRemovingTests {
  /// photos by their ids. a bad one does not go, and a lost one does not come back
  final class Library: Sendable {
    let inside: Mutex<Set<Int>>
    let log = Mutex<[String]>([])
    let bad: Set<Int>, lost: Set<Int>, unsaved: Set<Int>
    let took: Duration
    /// it waits here after so many
    let holdsAfter: Int
    let goOn = Mutex(false)

    init(_ photos: ClosedRange<Int>, bad: Set<Int> = [], lost: Set<Int> = [], unsaved: Set<Int> = [], took: Duration = .zero, holdsAfter: Int = .max) {
      inside = Mutex(Set(photos))
      (self.bad, self.lost, self.unsaved, self.took, self.holdsAfter) = (bad, lost, unsaved, took, holdsAfter)
    }
    var photos: [Int] { inside.withLock { $0.sorted() } }

    func out(_ photo: Int, _ trash: TrashCan?, _ anyway: Bool) throws(RemovalProblem) -> RemovedPhoto? {
      if took > .zero { Thread.sleep(forTimeInterval: took / .seconds(1)) }
      if log.withLock({ $0.append("out \(photo)"); return $0.count }) > holdsAfter {
        while !goOn.withLock({ $0 }) { usleep(1000) }
      }
      if unsaved.contains(photo), !anyway { throw RemovalProblem(reason: "Unsaved.", losesEdits: true) }
      if bad.contains(photo) { throw RemovalProblem(reason: "Bad.") }
      guard inside.withLock({ $0.remove(photo) }) != nil else { return nil }
      return RemovedPhoto(photos: [photo], path: "/p/\(photo).jpg", files: [])
    }
    func back(_ removed: RemovedPhoto) throws(RemovalProblem) -> FileFailure? {
      if took > .zero { Thread.sleep(forTimeInterval: took / .seconds(1)) }
      log.withLock { $0.append("back \(removed.photos[0])") }
      if lost.contains(removed.photos[0]) { throw RemovalProblem(reason: "Lost.") }
      inside.withLock { $0.formUnion(removed.photos) }
      return nil
    }
  }
  let undo = UndoManager()

  init() { undo.groupsByEvent = false }

  func removing(_ library: Library, patience: Duration = .seconds(60)) -> PhotoRemoving {
    let r = PhotoRemoving(trash: .folder(URL(filePath: "/none")), patience: patience, takeOut: library.out, putBack: library.back)
    r.undoManager = undo
    return r
  }

  @Test func oneTheLibraryDoesNotTakeStays() async {
    let library = Library(1...3), r = removing(library)
    var stayed: [Int] = []
    r.prepare = { _, _ in [2] }
    r.onOut = { stayed = $1 }
    r.remove([1, 2], .trash, names: [:])
    await r.finished()
    #expect(library.photos == [2, 3] && stayed == [2] && library.log.withLock { $0 } == ["out 1"])
    #expect(r.trouble?.failures.map(\.reason) == [RemovalProblem.library.reason])
  }

  @Test func oneStepForAll() async {
    let library = Library(1...6), r = removing(library)
    var left: [[Int]] = [], out: [[Int]] = [], back: [[Int]] = []
    r.onLeaving = { left.append($0) }
    r.onOut = { photos, stayed in out.append(photos); #expect(stayed.isEmpty) }
    r.onBack = { photos, stayed in back.append(photos); #expect(stayed.isEmpty) }
    r.remove([3, 1, 2], .trash, names: [:])
    #expect(left == [[3, 1, 2]] && r.isRunning)
    #expect(undo.undoActionName == "Move to Trash (3 Photos)")
    await r.finished()
    #expect(library.photos == [4, 5, 6] && out == [[3, 1, 2]] && r.trouble == nil && r.progress == nil)
    undo.undo()
    #expect(undo.redoActionName == "Move to Trash (3 Photos)")
    await r.finished()
    // the last one first
    #expect(library.log.withLock { $0 } == ["out 3", "out 1", "out 2", "back 2", "back 1", "back 3"])
    #expect(library.photos == Array(1...6) && back == [[3, 1, 2]])
    undo.redo()
    await r.finished()
    #expect(library.photos == [4, 5, 6] && left.count == 2)
    undo.undo()
    await r.finished()
    #expect(library.photos == Array(1...6))
    r.remove([4], .library, names: [:])
    #expect(undo.undoActionName == "Remove from Library")
    await r.finished()
  }

  @Test func whatStayedIsTold() async {
    let r = removing(Library(1...4, bad: [2, 3]))
    var stayed: [Int] = []
    r.onOut = { stayed = $1 }
    r.remove([1, 2, 3], .trash, names: [2: "B.jpg", 3: "C.jpg"])
    await r.finished()
    #expect(stayed == [2, 3])
    #expect(r.trouble?.summary == "2 of 3 photos weren’t moved to the Trash.")
    #expect(r.trouble?.failures == [FileFailure(path: "B.jpg", reason: "Bad."), FileFailure(path: "C.jpg", reason: "Bad.")])
    // what is done next is told of anew
    undo.undo()
    #expect(r.trouble == nil)
    await r.finished()
  }

  @Test func thoseWithUnsavedEditsGoOnlyIfAskedAgain() async {
    let library = Library(1...4, bad: [4], unsaved: [2, 3]), r = removing(library)
    // never the file itself
    r.remove([2], .trash, names: [2: "B.jpg"])
    await r.finished()
    #expect(r.trouble?.canGoOn == false)
    r.remove([1, 2, 3, 4], .library, names: [2: "B.jpg", 3: "C.jpg"])
    await r.finished()
    #expect(library.photos == [2, 3, 4] && r.trouble?.canGoOn == true && r.trouble?.failures.count == 3)
    r.removeAnyway()
    await r.finished()
    #expect(library.photos == [4] && r.trouble == nil && undo.undoActionName == "Remove from Library (2 Photos)")
    undo.undo()
    await r.finished()
    #expect(library.photos == [2, 3, 4])
    undo.redo()
    await r.finished()
    #expect(library.photos == [4])
  }

  // undo would do nothing
  @Test func nothingGoneIsNoStep() async {
    let r = removing(Library(1...4, bad: [2]))
    r.remove([2], .trash, names: [2: "B.jpg"])
    await r.finished()
    #expect(r.trouble?.summary == "“B.jpg” wasn’t moved to the Trash. Bad.")
    #expect(!undo.canUndo && !undo.canRedo)
  }

  @Test func whatCannotComeBackIsTriedAgain() async {
    let library = Library(1...3, lost: [2]), r = removing(library)
    var stayed: [Int] = []
    r.onBack = { stayed = $1 }
    r.remove([1, 2, 3], .trash, names: [:])
    await r.finished()
    undo.undo()
    await r.finished()
    #expect(library.photos == [1, 3] && stayed == [2])
    #expect(r.trouble?.summary == "1 of 3 photos wasn’t brought back.")
    #expect(r.trouble?.failures == [FileFailure(path: "/p/2.jpg", reason: "Lost.")])
    undo.redo()
    await r.finished()
    #expect(library.photos.isEmpty)
    undo.undo()
    await r.finished()
    #expect(library.log.withLock { $0.filter { $0 == "back 2" }.count } == 2)
  }

  @Test func undoOnTheWayLeavesTheRest() async {
    let library = Library(1...50, holdsAfter: 5), r = removing(library)
    var stayed = 0
    r.onOut = { stayed = $1.count }
    r.remove(Array(1...50), .trash, names: [:])
    await until { library.log.withLock { $0.count > 5 } }
    undo.undo()
    library.goOn.withLock { $0 = true }
    await r.finished()
    #expect(library.photos == Array(1...50) && stayed == 44)
    #expect(r.trouble == nil && undo.canRedo)
    undo.redo()
    await r.finished()
    #expect(library.photos.isEmpty)
  }

  @Test func stoppedItKeepsWhatIsDone() async {
    let library = Library(1...50, took: .milliseconds(1), holdsAfter: 20), r = removing(library, patience: .zero)
    r.remove(Array(1...50), .trash, names: [:])
    await until { library.log.withLock { $0.count > 20 } }
    r.stop()
    library.goOn.withLock { $0 = true }
    await r.finished()
    #expect(library.photos.count == 29 && undo.canUndo && r.trouble == nil)
    undo.undo()
    await r.finished()
    #expect(library.photos.count == 50)
  }

  @Test func itTellsHowFarItIs() async {
    let r = removing(Library(1...60, took: .milliseconds(10)), patience: .milliseconds(50))
    var told: [PhotoRemoving.Progress] = []
    r.remove(Array(1...60), .trash, names: [:])
    await until {
      if let p = r.progress, told.last != p { told.append(p) }
      return !r.isRunning
    }
    #expect(told.count > 1 && told.map(\.done) == told.map(\.done).sorted() && told.allSatisfy { $0.total == 60 && !$0.isBack })
    #expect(r.progress == nil)
  }

  // marks and this are one order of steps
  @Test func amongMarksItIsAStepOfItsOwn() async {
    let r = removing(Library(1...3))
    let marks = CurrentMarks(writer: LibraryWriter { _ in .whole }, read: { _ in PhotoMarks() })
    marks.undoManager = undo
    marks.show(PhotoMarks(), of: 1)
    marks.rate(3)
    r.remove([1], .trash, names: [:])
    marks.show(PhotoMarks(), of: 2)
    marks.set(PhotoFlag.pick)
    #expect(undo.undoActionName == "Pick")
    undo.undo()
    #expect(undo.undoActionName == "Move to Trash")
    undo.undo()
    #expect(undo.undoActionName == "Rating" && undo.redoActionName == "Move to Trash")
    await r.finished()
    marks.goTo = { marks.show(PhotoMarks(stars: 3, flag: .none, labels: []), of: $0) }
    undo.undo()
    #expect(marks.image == 1 && marks.marks == PhotoMarks())
    undo.redo()
    undo.redo()
    undo.redo()
    #expect(undo.undoActionName == "Pick" && !undo.canRedo)
    await r.finished()
  }

  @Test func whatTheMenuSays() {
    #expect(PhotoRemoving.Kind.trash.title(1) == "Move to Trash" && PhotoRemoving.Kind.trash.title(3) == "Move 3 Photos to Trash")
    #expect(PhotoRemoving.Kind.library.title(0) == "Remove from Library" && PhotoRemoving.Kind.library.title(2) == "Remove 2 Photos from Library")
  }
}
