import Foundation
import Observation
import Synchronization
import Testing
@testable import DarktableKit

private func made(_ id: Int, folder: Int = 1, flag: PhotoFlag = .none) -> LibraryPhoto {
  LibraryPhoto(id: id, folder: folder, name: "P\(id).ARW", version: 0, marks: PhotoMarks(stars: 0, flag: flag, labels: []),
               isEdited: false, captured: nil, added: nil)
}

private extension PhotoList {
  init(ids: [Int]) { self.init(ids.map { made($0) }) }
  init(ids: [Int], after last: PhotoList) { self.init(ids.map { made($0) }, after: last) }
}

struct PhotoListTests {
  @Test func stepsEndAtTheEnds() {
    let list = PhotoList(ids: [3, 1, 2])
    #expect(list.photo(from: 3, by: 1)?.id == 1)
    #expect(list.photo(from: 3, by: -1) == nil)
    #expect(list.photo(from: 2, by: 1) == nil)
    #expect(list.photo(from: 2, by: -2)?.id == 3)
    #expect(PhotoList().photo(from: 3, by: 1) == nil)
  }

  // with no photo open, or one of another folder
  @Test(arguments: [nil, 9]) func fromOutsideTheFirstOrTheLast(from: Int?) {
    let list = PhotoList(ids: [3, 1, 2])
    #expect(list.photo(from: from, by: 1)?.id == 3)
    #expect(list.photo(from: from, by: -1)?.id == 2)
    #expect(PhotoList().photo(from: from, by: -1) == nil)
  }

  @Test func whereToGoOnAsSomeLeave() {
    let list = PhotoList(ids: [1, 2, 3, 4, 5])
    #expect(list.photo(after: 2, without: [2])?.id == 3)
    #expect(list.photo(after: 2, without: [2, 3, 5])?.id == 4)
    #expect(list.photo(after: 4, without: [4, 5, 3])?.id == 2)
    #expect(list.photo(after: 2, without: [1, 2, 3, 4, 5]) == nil)
    // it had left the list
    #expect(PhotoList(ids: [1, 2, 4, 5], after: list).photo(after: 3, without: [3])?.id == 4)
  }

  // unflagged while Picked is shown: the next is the one after it, as if it
  // was still there, and none is skipped
  @Test func aPhotoThatLeftKeepsItsPlace() {
    var list = PhotoList(ids: [1, 2, 3, 4, 5])
    list = PhotoList(ids: [1, 2, 4, 5], after: list)
    #expect(list.photo(from: 3, by: 1)?.id == 4)
    #expect(list.photo(from: 3, by: -1)?.id == 2)
    #expect(list.photo(from: 3, by: 2)?.id == 5)
    // others go too
    list = PhotoList(ids: [1, 5], after: list)
    #expect(list.photo(from: 3, by: 1)?.id == 5)
    #expect(list.photo(from: 3, by: -1)?.id == 1)
    // undo can go back to any of them
    #expect(list.photo(from: 4, by: 1)?.id == 5)
    #expect(list.photo(from: 2, by: -1)?.id == 1)
    // and it comes back
    list = PhotoList(ids: [1, 3, 5], after: list)
    #expect(list.photo(from: 3, by: 1)?.id == 5)
    #expect(list.place(of: 3) == 1)
  }

  @Test func theFirstOrTheLastLeft() {
    let list = PhotoList(ids: [1, 2, 3])
    let noFirst = PhotoList(ids: [2, 3], after: list)
    #expect(noFirst.photo(from: 1, by: 1)?.id == 2)
    #expect(noFirst.photo(from: 1, by: -1) == nil)
    let noLast = PhotoList(ids: [1, 2], after: list)
    #expect(noLast.photo(from: 3, by: 1) == nil)
    #expect(noLast.photo(from: 3, by: -1)?.id == 2)
    #expect(PhotoList(ids: [], after: list).photo(from: 3, by: -1) == nil)
  }
}

struct FolderNamesTests {
  @Test func onlyThoseAlikeAreToldApart() {
    #expect(FolderNames.details(of: ["/a/f1/img", "/a/f2/img", "/a/shoot"]) == ["/a/f1/img": "f1", "/a/f2/img": "f2"])
  }

  @Test func asManyAboveAsItTakes() {
    #expect(FolderNames.details(of: ["/a/f1/x/img", "/a/f2/x/img", "/b/img", "/img"])
            == ["/a/f1/x/img": "f1/x", "/a/f2/x/img": "f2/x", "/b/img": "b", "/img": "/"])
  }
}

@MainActor struct LibraryBrowserTests {
  /// a library in memory: folder 1 has photos 1-3, folder 2 4-5
  final class Library: Sendable {
    struct Content {
      var folders = [SavedFolder(path: "/p/one", count: 3, folders: [1]), SavedFolder(path: "/p/two", count: 2, folders: [2])]
      var photos = (1...5).map { made($0, folder: $0 < 4 ? 1 : 2) }
      var albums: [Int: Set<Int>] = [:], albumNames: [Int: String] = [:]
      /// a list is read, and then waits this long
      var delay: [PhotoSource: Duration] = [:]
      /// once the photos are read, before the list has them
      var onRead: (@Sendable () async -> Void)?
    }
    let content = Mutex(Content())

    func give(_ flag: PhotoFlag, to id: Int) {
      content.withLock { $0.photos[$0.photos.firstIndex { $0.id == id }!].marks.set(flag) }
    }
    static func date(_ captured: Date) -> (year: Int, month: Int) {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = .gmt
      let c = calendar.dateComponents([.year, .month], from: captured)
      return (c.year!, c.month!)
    }
    /// photo 1 has no date, 2 to 4 are of December 2025, 5 of January 2026
    func dated() {
      content.withLock { c in
        c.photos = c.photos.map { p in
          let time = [2: "2025-12-01T00:00:00Z", 3: "2025-12-05T00:00:00Z", 4: "2025-12-31T23:59:59Z", 5: "2026-01-01T00:00:00Z"][p.id]
          return LibraryPhoto(id: p.id, folder: p.folder, name: p.name, version: 0, marks: p.marks, isEdited: false,
                              captured: time.map { try! Date($0, strategy: .iso8601) }, added: nil, aspect: nil)
        }
      }
    }
    var years: [PhotoYear] {
      let dates = content.withLock(\.photos).compactMap(\.captured).map(Self.date)
      return PhotoYear.years(of: Dictionary(grouping: dates) { $0.year * 100 + $0.month }.sorted { $0.key > $1.key }
        .map { PhotoYear.Month(year: $0.key / 100, month: $0.key % 100, count: $0.value.count) })
    }
    func rate(_ stars: Int, _ id: Int) {
      content.withLock { $0.photos[$0.photos.firstIndex { $0.id == id }!].marks.rate(stars) }
    }
    func list(_ source: PhotoSource) -> [LibraryPhoto] {
      content.withLock { c in
        c.photos.filter { p in
          switch source {
          case .all, .recentlyAdded: true
          case .picked: p.marks.flag == .pick
          case .rejected: p.marks.flag == .reject
          case .rated(let stars): p.marks.flag != .reject && p.marks.stars >= stars
          case .year(let year): p.captured.map { Self.date($0).year == year } ?? false
          case .month(let year, let month): p.captured.map { Self.date($0) == (year, month) } ?? false
          case .folder(let path): c.folders.first { $0.path == path }?.folders.contains(p.folder) == true
          case .album(let id): c.albums[id]?.contains(p.id) == true
          case .added(let from, _, _): p.id > Int(from.timeIntervalSince1970)
          }
        }
      }
    }
    var reader: LibraryBrowser.Reader {
      .init(folders: { self.content.withLock(\.folders) },
            states: { Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0.id == "/p/two" ? .missing : .present) }) },
            photos: { source, _ in
              let list = self.list(source)
              if let delay = self.content.withLock({ $0.delay[source] }) { try? await Task.sleep(for: delay) }
              await self.content.withLock(\.onRead)?()
              return list
            },
            counts: { Dictionary(uniqueKeysWithValues: $0.map { ($0, self.list($0).count) }) },
            albums: { self.content.withLock { c in c.albumNames.sorted { $0.key < $1.key }.map { PhotoAlbum(id: $0.key, name: $0.value, count: c.albums[$0.key]?.count ?? 0) } } },
            years: { self.years })
    }
  }

  let library = Library()
  let defaults = Fixture.defaults()

  func browser() -> LibraryBrowser { LibraryBrowser(reader: library.reader, defaults: defaults, pause: .milliseconds(1)) }
  func ids(_ b: LibraryBrowser) -> [Int] { b.list.photos.map(\.id) }

  @Test func aFirstLaunchShowsAllPhotos() async {
    let b = browser()
    await b.load()
    #expect(b.isLoaded && b.selection == .all && ids(b) == [1, 2, 3, 4, 5])
    #expect(b.counts.filter { $0.value > 0 } == [.all: 5, .recentlyAdded: 5])
    #expect(PhotoSource.ratings.allSatisfy { b.counts[$0] == 0 })
    #expect(b.states == ["/p/one": .present, "/p/two": .missing])
  }

  @Test(arguments: [PhotoSource.picked, .rejected, .recentlyAdded, .rated(1), .rated(5), .folder("/p/two"), .all])
  func theSelectionIsKeptOverALaunch(source: PhotoSource) async {
    let before = browser()
    await before.load()
    await before.choose(source)
    let after = browser()
    await after.load()
    #expect(after.selection == source)
    #expect(ids(after) == library.list(source).map(\.id))
  }

  @Test func theLastImportIsKeptAndGivesWayToTheNext() async {
    let one = PhotoSource.added(from: Date(timeIntervalSince1970: 3), to: .now), two = PhotoSource.added(from: Date(timeIntervalSince1970: 4), to: .now)
    let before = browser()
    before.imported(one)
    await before.load()
    #expect(before.selection == .all && before.counts[one] == 2)
    await before.choose(one)
    #expect(ids(before) == [4, 5])
    let after = browser()
    after.imported(one)
    await after.load()
    #expect(after.selection == one && ids(after) == [4, 5])
    after.imported(two)
    await after.load()
    #expect(after.selection == two && ids(after) == [5])
    // the library was put aside, and the import with it
    let other = browser()
    await other.load()
    #expect(other.selection == .all)
  }

  // its photos' ids may be others in another library
  @Test func aFolderIsKeptByItsPath() async {
    let before = browser()
    await before.load()
    await before.choose(.folder("/p/two"))
    library.content.withLock {
      $0.folders = [SavedFolder(path: "/p/one", count: 2, folders: [2]), SavedFolder(path: "/p/two", count: 3, folders: [1])]
    }
    let after = browser()
    await after.load()
    #expect(after.selection == .folder("/p/two") && ids(after) == [1, 2, 3])
  }

  @Test func aFolderGoneFromTheLibraryGivesAllPhotos() async {
    let b = browser()
    await b.load()
    await b.choose(.folder("/p/two"))
    library.content.withLock { $0.folders.removeLast(); $0.photos.removeLast(2) }
    let after = browser()
    await after.load()
    #expect(after.selection == .all && ids(after) == [1, 2, 3])
    // and while the app runs
    await b.load()
    #expect(b.selection == .all && ids(b) == [1, 2, 3])
  }

  // of files dropped again that are in the library: the folder that has them
  @Test func whatIsShownOfPhotosAdded() async {
    let b = browser()
    library.content.withLock { $0.folders.append(SavedFolder(path: "/p", count: 5, folders: [1, 2])) }
    await b.load()
    var report = AddReport()
    report.known = [1]
    report.folders = [2]
    #expect(b.source(of: report) == .folder("/p/two"))
    report.folders = [1, 2]
    #expect(b.source(of: report) == .folder("/p"))
    report.folders = [1, 3]
    #expect(b.source(of: report) == nil)
    report.folder = "/p/three"
    #expect(b.source(of: report) == .folder("/p/three"))
    #expect(b.source(of: AddReport()) == nil)
  }

  @Test func theLastChosenIsTheOneListed() async {
    let b = browser()
    await b.load()
    library.content.withLock { $0.delay[.folder("/p/one")] = .milliseconds(300) }
    async let slow: Void = b.choose(.folder("/p/one"))
    try? await Task.sleep(for: .milliseconds(20))
    async let quick: Void = b.choose(.folder("/p/two"))
    _ = await (slow, quick)
    #expect(b.selection == .folder("/p/two") && ids(b) == [4, 5])
  }

  @Test func aMarkTheLibraryDidNotTakeGoesOnShowing() async {
    let b = browser()
    b.marksWritten = { false }
    await b.load()
    let picked = PhotoMarks(stars: 0, flag: .pick, labels: [])
    b.gave(picked, to: 2)
    try? await Task.sleep(for: .milliseconds(50))
    await b.load()
    #expect(b.list.photos.first { $0.id == 2 }?.marks == picked)
    b.marksWritten = { true }
    b.gave([:])
    await until { b.list.photos.first { $0.id == 2 }?.marks == PhotoMarks() }
  }

  @Test func aMarkShowsAtOnceAndTheListFollows() async {
    for id in 1...3 { library.give(.pick, to: id) }
    let b = browser()
    var changes: [LibraryBrowser.Change] = []
    b.onChange = { changes.append($0) }
    b.marksWritten = { [library] in library.give(.none, to: 2); return true }
    await b.load()
    await b.choose(.picked)
    #expect(changes == [.source, .source])
    b.gave(PhotoMarks(), to: 2)
    #expect(b.list.photos[1].marks.flag == .none)
    #expect(changes.last == .marks([2]))
    await until { b.counts[.picked] == 2 }
    #expect(ids(b) == [1, 3] && changes.last == .photos)
    // the photo in the window has its place still
    #expect(b.list.photo(from: 2, by: 1)?.id == 3 && b.list.photo(from: 2, by: -1)?.id == 1)
  }

  @Test(arguments: [PhotoSource.year(2025), .month(year: 2025, month: 12)])
  func aDateIsKeptOverALaunchAndGoesWithItsLastPhoto(source: PhotoSource) async {
    library.dated()
    let before = browser()
    await before.load()
    #expect(before.years.map(\.year) == [2026, 2025] && before.openYears == [])
    await before.choose(source)
    #expect(ids(before) == [2, 3, 4])
    let b = browser()
    await b.load()
    // a month that is chosen is in sight
    #expect(b.selection == source && b.openYears == (source == .year(2025) ? [] : [2025]) && b.dateRows.contains(source))
    let photos = library.content.withLock(\.photos)
    library.content.withLock { $0.photos.remove(at: 1) }
    await b.load()
    #expect(b.selection == source && b.years.last?.count == 2)
    library.content.withLock { $0.photos.removeAll { [3, 4].contains($0.id) } }
    await b.load()
    #expect(b.selection == .all && ids(b) == [1, 5] && b.years.map(\.year) == [2026])
    // brought back, as with a folder
    library.content.withLock { $0.photos = photos }
    await b.load()
    #expect(b.selection == source && ids(b) == [2, 3, 4])
    library.content.withLock { $0.photos.removeAll { $0.captured != nil } }
    let after = browser()
    await after.load()
    #expect(after.selection == .all && after.years == [])
  }

  @Test func theArrowsInTheYears() async {
    library.dated()
    let b = browser(), month = PhotoSource.month(year: 2025, month: 12)
    await b.load()
    #expect(b.dateRows == [.year(2026), .year(2025)])
    #expect(b.dateRow(of: .year(2025))?.tree.move(.right) == .open && b.dateRow(of: .year(2025))?.tree.move(.left) == .stay)
    #expect(b.dateRow(of: month) == nil && b.dateRow(of: .all) == nil)
    b.setOpen(true, year: 2025)
    #expect(b.dateRows == [.year(2026), .year(2025), month])
    #expect(b.dateRow(of: .year(2025))?.tree.move(.right) == .choose(month) && b.dateRow(of: .year(2025))?.tree.move(.left) == .close)
    #expect(b.dateRow(of: month)?.tree.move(.left) == .choose(.year(2025)) && b.dateRow(of: month)?.tree.move(.right) == .stay)
  }

  @Test func aPhotoLeavesItsRatingAndTheCountsFollow() async {
    for id in 1...3 { library.rate(4, id) }
    let b = browser()
    b.marksWritten = { [library] in library.rate(3, 2); return true }
    await b.load()
    await b.choose(.rated(4))
    #expect(ids(b) == [1, 2, 3] && b.counts[.rated(4)] == 3 && b.counts[.rated(5)] == 0)
    var marks = PhotoMarks()
    marks.rate(3)
    b.gave(marks, to: 2)
    #expect(ids(b) == [1, 2, 3])
    await until { b.counts[.rated(4)] == 2 }
    #expect(ids(b) == [1, 3] && b.counts[.rated(3)] == 3)
    #expect(b.list.photo(from: 2, by: 1)?.id == 3)
  }

  // the list was read before the mark was written
  @Test func aListReadTooEarlyDoesNotTakeAMarkBack() async {
    let b = browser()
    await b.load()
    b.marksWritten = { try? await Task.sleep(for: .seconds(60)); return true }
    library.content.withLock { $0.delay[.all] = .milliseconds(100) }
    async let read: Void = b.choose(.all)
    try? await Task.sleep(for: .milliseconds(20))
    var marks = PhotoMarks()
    marks.rate(4)
    b.gave(marks, to: 3)
    await read
    #expect(b.list.photos[2].marks.stars == 4)
    await b.choose(.folder("/p/one"))
    #expect(b.list.photos[2].marks.stars == 4)
  }

  // cropped: it keeps its proportions until the new ones are known, and does
  // not go to the whole photo's in between
  @Test func aCroppedPhotosProportions() async {
    library.content.withLock { for i in $0.photos.indices { $0.photos[i].aspect = 1.5 } }
    let b = browser()
    var changes: [LibraryBrowser.Change] = []
    await b.load()
    #expect(b.unmeasured == [])
    b.measured([2: 0.75])
    b.onChange = { changes.append($0) }
    library.content.withLock { $0.photos[1].isMeasured = false }
    await b.load()
    #expect(b.unmeasured == [2] && b.list.photos[1].aspect == 0.75 && changes.allSatisfy { $0 == .marks([]) })
    library.content.withLock { $0.photos[1].isMeasured = true; $0.photos[1].aspect = 2 }
    b.measured([2: 2])
    #expect(b.list.photos[1].aspect == 2 && changes.last == .shapes([2]))
    // the list being read then is of before
    library.content.withLock { $0.delay[.all] = .milliseconds(100) }
    async let read: Void = b.choose(.all)
    try? await Task.sleep(for: .milliseconds(20))
    b.measured([3: 0.5])
    await read
    #expect(b.list.photos[2].aspect == 0.5)
  }

  // it would be decoded for it once more
  @Test func whatWasMeasuredDuringAReadIsNotMeasuredAgain() async {
    library.content.withLock { for i in $0.photos.indices { $0.photos[i].isMeasured = false } }
    let b = browser()
    library.content.withLock { $0.onRead = { await b.measured([2: 0.5]) } }
    await b.load()
    #expect(b.unmeasured == library.content.withLock { $0.photos.map(\.id).filter { $0 != 2 } })
  }

  // all that draws the list would be drawn again
  @Test func measuredAsItWasIsNoChangeOfTheList() async {
    let b = browser()
    await b.load()
    b.measured([2: 0.5])
    let writes = Mutex(0)
    withObservationTracking { _ = b.list } onChange: { writes.withLock { $0 += 1 } }
    b.measured([2: 0.5])
    #expect(writes.withLock { $0 } == 0)
    b.measured([2: 0.75])
    #expect(writes.withLock { $0 } == 1 && b.list.photos[1].aspect == 0.75)
  }

  @Test func readAgainWithNothingNewItTellsNothing() async {
    let b = browser()
    await b.load()
    var told = 0
    b.onChange = { _ in told += 1 }
    await b.load()
    #expect(told == 0)
  }

  // rated while they are sorted by it, photos stay where they are until they
  // are sorted again
  @Test func ratingDoesNotMoveAPhoto() async {
    let b = browser()
    func rate(_ stars: Int, _ photo: Int) {
      let marks = PhotoMarks(stars: stars, flag: .none, labels: [])
      b.gave(marks, to: photo)
      library.content.withLock { c in
        c.photos[c.photos.firstIndex { $0.id == photo }!].marks = marks
        c.photos.sort { ($1.marks.stars, $0.id) < ($0.marks.stars, $1.id) }
      }
    }
    await b.load()
    let ids = b.list.photos.map(\.id)
    let stars = PhotoOrder(key: .stars, descending: true)
    await b.sort(by: stars)
    rate(5, ids.last!)
    await b.load()
    #expect(b.list.photos.map(\.id) == ids)
    // a photo that comes is sorted in
    library.content.withLock { $0.photos.insert(made(99), at: 1) }
    await b.load()
    #expect(b.list.photos.map(\.id) == ids + [99])
    await b.sort(by: stars)
    #expect(b.list.photos.map(\.id) == [ids.last!, 99] + ids.dropLast())
    // by anything else they follow at once
    await b.sort(by: PhotoOrder())
    library.content.withLock { $0.photos.reverse() }
    await b.load()
    #expect(b.list.photos.first?.id != ids.last)
  }

  @Test func theOrderIsKept() async {
    let b = browser()
    #expect(b.order == PhotoOrder())
    await b.sort(by: PhotoOrder(key: .name, descending: true))
    #expect(browser().order == PhotoOrder(key: .name, descending: true))
    // a test's is not the user's
    await b.choose(.all, by: PhotoOrder(key: .added))
    #expect(browser().order == PhotoOrder(key: .name, descending: true))
    for key in PhotoOrder.Key.allCases {
      for descending in [false, true] {
        let order = PhotoOrder(key: key, descending: descending)
        #expect(PhotoOrder(stored: order.stored) == order)
      }
    }
    #expect(PhotoOrder(stored: "x-name") == nil && PhotoOrder(stored: "") == nil && PhotoOrder(stored: nil) == nil)
    #expect(PhotoOrder().by(.stars).descending && PhotoOrder(descending: true).by(.captured).descending)
  }

  @Test func whatIsToGoLeavesAtOnce() async {
    let b = browser()
    await b.load()
    let ids = b.list.photos.map(\.id)
    var changes: [LibraryBrowser.Change] = []
    b.onChange = { changes.append($0) }
    b.hide([ids[1]])
    #expect(b.list.photos.map(\.id) == ids.filter { $0 != ids[1] } && changes == [.photos] && b.hides(ids[1]))
    // the library still has it
    await b.load()
    #expect(b.list.place(of: ids[1]) == nil && changes == [.photos])
    b.unhide([ids[1]])
    await b.load()
    #expect(b.list.photos.map(\.id) == ids && changes == [.photos, .photos])
  }

  @Test func anAlbumIsKeptByItsNameAndComesBack() async {
    library.content.withLock { ($0.albums, $0.albumNames) = ([7: [2, 4], 8: []], [7: "Trip", 8: "Empty"]) }
    let b = browser()
    await b.load()
    await b.choose(.album(7))
    #expect(ids(b) == [2, 4] && b.albums.map(\.count) == [2, 0])
    library.content.withLock { $0.albumNames[7] = "Journey" }
    await b.load()
    #expect(b.selection == .album(7) && defaults.string(forKey: LibraryBrowser.selectionKey) == "album:Journey")
    // another library, with other numbers
    library.content.withLock { ($0.albums, $0.albumNames) = ([3: [1]], [3: "Journey"]) }
    let next = browser()
    await next.load()
    #expect(next.selection == .album(3) && ids(next) == [1])
    // deleted, and undone
    library.content.withLock { $0.albumNames = [:] }
    await next.load()
    #expect(next.selection == .all && ids(next).count == 5)
    library.content.withLock { $0.albumNames = [3: "Journey"] }
    await next.load()
    #expect(next.selection == .album(3) && ids(next) == [1])
  }

  @Test func aFolderThatComesBackIsChosenAgain() async throws {
    let b = browser()
    await b.load()
    let folder = try #require(b.folders.first), all = library.content.withLock { $0.folders }
    await b.choose(folder.source)
    library.content.withLock { $0.folders.removeAll { $0.id == folder.id } }
    await b.load()
    #expect(b.selection == .all)
    library.content.withLock { $0.folders = all }
    await b.load()
    #expect(b.selection == folder.source)
    // the user went on to another row
    library.content.withLock { $0.folders.removeAll { $0.id == folder.id } }
    await b.load()
    await b.choose(.picked)
    library.content.withLock { $0.folders = all }
    await b.load()
    #expect(b.selection == .picked)
  }
}
