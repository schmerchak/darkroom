import Testing
@testable import DarktableKit

struct PhotoPressTests {
  let list = PhotoList((0..<10).map {
    LibraryPhoto(id: $0, folder: 1, name: "\($0)", version: 0, marks: PhotoMarks(), isEdited: false, captured: nil, added: nil)
  })
  func selected(_ photos: [Int]) -> PhotoSelection {
    var selection = PhotoSelection()
    selection.select(photos)
    return selection
  }

  @Test func onlyOneOfSeveralWaitsToBeLetGo() {
    #expect(PhotoPress(on: 3, selected([2, 3]), hasKeys: false).waits)
    #expect(!PhotoPress(on: 3, selected([3]), hasKeys: false).waits)
    #expect(!PhotoPress(on: 4, selected([2, 3]), hasKeys: false).waits)
    #expect(!PhotoPress(on: 4, selected([]), hasKeys: false).waits)
    #expect(!PhotoPress(on: 3, selected([2, 3]), hasKeys: true).waits)
  }

  @Test func aDragLeavesTheSelectionAsItWas() {
    let several = selected([2, 3])
    #expect(PhotoPress(on: 3, several, hasKeys: false).dragged(from: several) == several)
    // the press selected it
    #expect(PhotoPress(on: 5, several, hasKeys: false).dragged(from: selected([5])) == several)
    #expect(PhotoPress(on: 5, selected([]), hasKeys: false).dragged(from: selected([5])).isEmpty)
  }

  @Test func withAKeyItIsDraggedWithThoseItWasAddedTo() {
    var now = selected([2, 3])
    now.toggle(5, in: list)
    #expect(PhotoPress(on: 5, selected([2, 3]), hasKeys: true).dragged(from: now).photos == [2, 3, 5])
    now = selected([2])
    now.extend(to: 5, in: list)
    #expect(PhotoPress(on: 5, selected([2]), hasKeys: true).dragged(from: now).photos == [2, 3, 4, 5])
    // Command took it out: it was one of them as it was pressed
    now = selected([2, 3])
    now.toggle(3, in: list)
    #expect(PhotoPress(on: 3, selected([2, 3]), hasKeys: true).dragged(from: now).photos == [2, 3])
  }
}
