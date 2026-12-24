import Testing
@testable import DarktableKit

struct GridSelectionTests {
  func list(_ ids: some Sequence<Int>, after last: PhotoList? = nil) -> PhotoList {
    let photos = ids.map { LibraryPhoto(id: $0, folder: 1, name: "\($0)", version: 0, marks: PhotoMarks(), isEdited: false, captured: nil, added: nil) }
    return last.map { PhotoList(photos, after: $0) } ?? PhotoList(photos)
  }

  @Test func aClickSelectsOne() {
    var s = GridSelection()
    s.select(4)
    s.select(7)
    #expect(s.photos == [7] && s.current == 7)
    s.select(nil)
    #expect(s.isEmpty && s.current == nil)
  }

  // the ids are in no order
  @Test func shiftExtendsAlongTheList() {
    let l = list([9, 3, 5, 1, 7, 2])
    var s = GridSelection()
    s.select(3)
    s.extend(to: 1, in: l)
    #expect(s.photos == [3, 5, 1] && s.current == 1)
    // from where it began, not from there on
    s.extend(to: 9, in: l)
    #expect(s.photos == [9, 3] && s.current == 9)
    s = GridSelection()
    s.extend(to: 5, in: l)
    #expect(s.photos == [5] && s.current == 5)
  }

  @Test func commandAddsAndTakesOut() {
    let l = list(0..<10)
    var s = GridSelection()
    s.select(2)
    s.toggle(6, in: l)
    #expect(s.photos == [2, 6] && s.current == 6)
    // the range goes on from there, and the first stays
    s.extend(to: 8, in: l)
    #expect(s.photos == [2, 6, 7, 8])
    s.extend(to: 7, in: l)
    #expect(s.photos == [2, 6, 7])
    s.toggle(7, in: l)
    #expect(s.photos == [2, 6] && s.current == 6)
    s.toggle(2, in: l)
    s.toggle(6, in: l)
    #expect(s.isEmpty && s.current == nil)
  }

  @Test func all() {
    var s = GridSelection()
    s.selectAll(of: list([]))
    #expect(s.isEmpty)
    s.selectAll(of: list(0..<5))
    #expect(s.photos.count == 5 && s.current == 0)
    s.select(3)
    s.selectAll(of: list(0..<5))
    #expect(s.photos.count == 5 && s.current == 3)
  }

  @Test func aRectangle() {
    var s = GridSelection()
    s.select(1)
    let start = s
    s.box([4, 5], adding: nil)
    #expect(s.photos == [4, 5] && s.current == 4)
    s.box([4, 5, 6], adding: start)
    #expect(s.photos == [1, 4, 5, 6] && s.current == 1)
    // drawn back over nothing
    s.box([], adding: nil)
    #expect(s.isEmpty && s.current == nil)
  }

  @Test func whatLeavesTheListIsNotSelected() {
    let first = list(0..<10)
    var s = GridSelection()
    s.select(3)
    s.extend(to: 6, in: first)
    var l = list([0, 1, 2, 3, 4, 5, 7, 8, 9], after: first)
    s.follow(l)
    #expect(s.photos == [3, 4, 5] && s.current == 5)
    // all of them: the next one
    l = list([0, 1, 2, 7, 8, 9], after: l)
    s.follow(l)
    #expect(s.photos == [7] && s.current == 7)
    s.select(9)
    s.follow(list([0, 1, 2, 7, 8], after: l))
    #expect(s.photos == [8])
    s.follow(list([]))
    #expect(s.isEmpty && s.current == nil)
  }

  // another order, or photos that come, change nothing
  @Test func staysAsTheListIsSortedAndGrows() {
    let first = list(0..<6)
    var s = GridSelection()
    s.select(2)
    s.toggle(4, in: first)
    let was = s
    s.follow(list([5, 4, 3, 2, 1, 0], after: first))
    #expect(s == was)
    s.follow(list(Array(20..<40) + Array(0..<6), after: first))
    #expect(s == was)
  }
}
