import CDTEngine
import Foundation
import Testing
@testable import DarktableKit

/// the library's folders and photos, on a made-up library of 3000 photos in
/// 3 folders, and an empty folder. other suites have photos of their own in
/// the same library
@Suite(.serialized) @MainActor
struct PhotoLibraryTests {
  static let count = 3000
  static let first = 5_000_000
  static let now = Date(timeIntervalSince1970: 1_790_000_000)
  /// darktable's time, `days` before now
  static func time(_ days: Int) -> Int64 { (Int64(now.timeIntervalSince1970) + 62_135_596_800 - Int64(days) * 86400) * 1_000_000 }

  // photo n: folder n % 3, named by n backwards, captured n / 2 days ago (two
  // at a time; every 100th never), added n / 100 days ago, n % 6 stars, every
  // 7th rejected, every 5th picked, every 11th edited, red and blue for the 4th
  static let made: Bool = {
    _ = Fixture.engine
    var sql = "BEGIN;"
    for f in 0..<4 { sql += "INSERT INTO main.film_rolls (id, folder) VALUES (\(first + f), '/made/up \(f)/shoot \([10, 9, 2, 1][f])');" }
    for n in 0..<count {
      let id = first + n
      sql += """
        INSERT INTO main.images (id, group_id, film_id, filename, version, flags, datetime_taken, import_timestamp)
        VALUES (\(id), \(id), \(first + n % 3), 'P\(100000 - n).ARW', 0, \(n % 6 | (n % 7 == 0 ? 8 : 0)),
                \(n % 100 == 0 ? "NULL" : "\(time(n / 2))"), \(time(n / 100)));
        """
      if n % 11 == 0 { sql += "INSERT INTO main.history_hash (imgid, basic_hash, auto_hash, current_hash) VALUES (\(id), NULL, x'01', x'02');" }
      if n % 11 == 1 { sql += "INSERT INTO main.history_hash (imgid, basic_hash, auto_hash, current_hash) VALUES (\(id), x'02', x'01', x'01');" }
    }
    sql += "INSERT INTO main.color_labels (imgid, color) VALUES (\(first + 4), 0), (\(first + 4), 3);"
    // two duplicates of the last
    for v in 1...2 {
      sql += "INSERT INTO main.images (id, group_id, film_id, filename, version, flags, datetime_taken, import_timestamp) SELECT \(first + count + v), id, film_id, filename, \(3 - v), 0, datetime_taken, import_timestamp FROM main.images WHERE id = \(first + count - 1);"
    }
    sql += "INSERT INTO main.tagged_images (imgid, tagid) SELECT i.id, t.id FROM main.images AS i, data.tags AS t WHERE t.name = 'darktable|picked' AND i.id BETWEEN \(first) AND \(first + count - 1) AND (i.id - \(first)) % 5 = 0;"
    return dte_library_exec(sql + "COMMIT;") == 0
  }()

  init() { #expect(Self.made) }

  func photos(_ source: PhotoSource, _ order: PhotoOrder = PhotoOrder()) async -> [LibraryPhoto] {
    await PhotoLibrary.photos(in: source, by: order, now: Self.now).filter { (Self.first...Self.first + Self.count + 2).contains($0.id) }
  }
  /// a photo's n
  func n(_ p: LibraryPhoto) -> Int { p.id - Self.first }

  @Test func foldersByNameWithCounts() async {
    let mine = await PhotoLibrary.folders().filter { $0.path.hasPrefix("/made/") }
    #expect(mine.map(\.path) == ["/made/up 0/shoot 10", "/made/up 1/shoot 9", "/made/up 2/shoot 2"])
    #expect(mine.map(\.count) == [1000, 1000, 1002])
    let saved = SavedFolders(in: emptyFolder())
    _ = saved.change { content in content.places = (mine.map(\.path) + ["/made", "/made/up", "/made/up 0"]).map { .init(path: $0, isByHand: true, unseen: []) } }
    let rows = await PhotoLibrary.rows(of: saved)
    #expect(rows.map(\.name) == ["made", "shoot 2", "shoot 9", "shoot 10", "up", "up 0"])
    #expect(rows.map(\.count) == [3002, 1002, 1000, 1000, 0, 1000])
    #expect(await PhotoLibrary.states(of: rows).values.allSatisfy { $0 == .missing })
  }

  // read by themselves, without the whole list
  @Test func shorterReadsTellTheSame() async {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = .gmt
    // other tests change the library meanwhile
    for attempt in 1...1000 {
      let all = await PhotoLibrary.photos(in: .all)
      let ids = await PhotoLibrary.ids(), years = await PhotoLibrary.years(), folders = await PhotoLibrary.folders()
      let found = await Task.detached { folders.map { PhotoLibrary.folder(at: $0.path) } }.value
      let months = Dictionary(grouping: all.compactMap(\.captured)) { utc.component(.year, from: $0) * 100 + utc.component(.month, from: $0) }.mapValues(\.count)
      let listed = Dictionary(uniqueKeysWithValues: years.flatMap(\.months).map { ($0.year * 100 + $0.month, $0.count) })
      if ids == Set(all.map(\.id)), listed == months, found == folders.map(\.id) { return }
      if attempt == 1000 { #expect(ids == Set(all.map(\.id)) && listed == months && found == folders.map(\.id)) }
    }
  }

  // one without photos is none
  @Test func aFolderByItsPath() async {
    let found = await Task.detached { ["/made/up 0/shoot 10", "/made/up 3/shoot 1", "/made/up 0"].map { PhotoLibrary.folder(at: $0) } }.value
    #expect(found == [Self.first, nil, nil])
  }

  @Test func countsAreTheListsLengths() async {
    let sources = [PhotoSource.all, .picked, .rejected, .recentlyAdded, .folder("/made/up 0/shoot 10")] + PhotoSource.ratings
    // other tests add photos to the library meanwhile
    var counted: [PhotoSource: Int] = [:], listed = counted
    for _ in 0..<1000 where counted.isEmpty || counted != listed {
      counted = await PhotoLibrary.counts(of: sources, now: Self.now)
      for source in sources { listed[source] = await PhotoLibrary.photos(in: source, now: Self.now).count }
    }
    #expect(counted == listed)
    // of the made-up ones alone: a rejected one that has the tag is not picked
    #expect((counted[.picked] ?? 0) >= 514 && (counted[.rejected] ?? 0) >= 429 && counted[.folder("/made/up 0/shoot 10")] == 1000)
  }

  @Test func sources() async {
    #expect(await photos(.all).count == Self.count + 2)
    let picked = await photos(.picked), rejected = await photos(.rejected)
    #expect(Set(picked.map(n)) == Set((0..<Self.count).filter { $0 % 5 == 0 && $0 % 7 != 0 }))
    #expect(Set(rejected.map(n)) == Set((0..<Self.count).filter { $0 % 7 == 0 }))
    // rejected ones stay in the lists
    #expect(Set((await photos(.folder("/made/up 1"))).map(n)) == Set((0..<Self.count).filter { $0 % 3 == 1 }))
    #expect(Set((await photos(.recentlyAdded)).map(n)) == Set((0..<Self.count).filter { $0 / 100 <= 30 }
                                                               + [Self.count + 1, Self.count + 2]))
    #expect(await photos(.folder("/made/up 3")).isEmpty)
    #expect(await photos(.folder("/made/up")).isEmpty)
    // each once, in the order asked for, also of several folders
    let all = await photos(.folder("/made"), PhotoOrder(key: .name))
    #expect(all.map(\.id) == (await photos(.all, PhotoOrder(key: .name))).map(\.id))
  }

  // a rejected photo keeps its stars, and is in no rating
  @Test(arguments: 1...5) func rated(stars: Int) async {
    #expect(Set(await photos(.rated(stars)).map(n)) == Set((0..<Self.count).filter { $0 % 6 >= stars && $0 % 7 != 0 }))
  }

  /// darktable's time for what a camera's clock showed
  static func clock(_ time: String) -> Int64 {
    (Int64(try! Date(time + "Z", strategy: .iso8601).timeIntervalSince1970) + 62_135_596_800) * 1_000_000
  }

  // the edges of a month and a year, in years no other photo has
  @Test func years() async {
    let first = Self.first + 10_000
    let times = ["\(Self.clock("1851-12-31T23:59:59") + 999_999)", "\(Self.clock("1852-01-01T00:00:00"))", "\(Self.clock("1852-02-29T23:59:59"))",
                 "\(Self.clock("1852-03-01T00:00:00"))", "\(Self.clock("1852-12-31T23:59:59"))", "\(Self.clock("1853-01-01T00:00:00"))",
                 "\(Self.clock("9999-12-31T23:59:59"))", "NULL", "0"]
    var sql = "BEGIN; INSERT INTO main.film_rolls (id, folder) VALUES (\(first), '/dates');"
    for (n, time) in times.enumerated() {
      sql += "INSERT INTO main.images (id, group_id, film_id, filename, version, flags, datetime_taken) VALUES (\(first + n), \(first + n), \(first), 'D\(n).ARW', 0, 0, \(time));"
    }
    #expect(dte_library_exec(sql + "COMMIT;") == 0)
    func listed(_ source: PhotoSource) async -> [Int] {
      await PhotoLibrary.photos(in: source).map { $0.id - first }.filter(times.indices.contains)
    }
    let all = await PhotoLibrary.years()
    #expect(all.map(\.year) == all.map(\.year).sorted(by: >) && Set(all.map(\.year)).count == all.count)
    #expect(all.first?.year == 9999 && all.last?.year == 1851)
    let some = all.filter { (1851...1853).contains($0.year) }
    #expect(some.map(\.count) == [1, 4, 1])
    #expect(some.map { $0.months.map(\.month) } == [[1], [12, 3, 2, 1], [12]])
    #expect(await listed(.year(1851)) == [0])
    #expect(await listed(.month(year: 1851, month: 12)) == [0])
    #expect(await listed(.year(1852)) == [1, 2, 3, 4])
    #expect(await listed(.month(year: 1852, month: 1)) == [1])
    #expect(await listed(.month(year: 1852, month: 2)) == [2])
    #expect(await listed(.month(year: 1852, month: 3)) == [3])
    #expect(await listed(.month(year: 1852, month: 12)) == [4])
    #expect(await listed(.month(year: 1852, month: 4)) == [])
    #expect(await listed(.year(9999)) == [6])
    #expect(await listed(.month(year: 9999, month: 12)) == [6])
    // no time is none of the year 1 either, where the library's time starts
    #expect(await listed(.year(1)) == [])
    #expect(await listed(.month(year: 1, month: 1)) == [])
    #expect(await PhotoLibrary.counts(of: [.year(1852)])[.year(1852)] == 4)
    // gone, their years are too
    #expect(dte_library_exec("DELETE FROM main.images WHERE film_id = \(first); DELETE FROM main.film_rolls WHERE id = \(first);") == 0)
    #expect(await PhotoLibrary.years().allSatisfy { $0.year > 1853 && $0.year < 9999 })
  }

  @Test func namesOfMonths() {
    let english = Locale(identifier: "en_US"), russian = Locale(identifier: "ru_RU"), thai = Locale(identifier: "th_TH@calendar=buddhist")
    #expect(PhotoYear.name(ofMonth: 12, locale: english) == "December" && PhotoYear.name(ofMonth: 1, in: 2026, locale: english) == "January 2026")
    // as it stands alone, not as in a date
    #expect(PhotoYear.name(ofMonth: 12, locale: russian) == "декабрь")
    #expect(PhotoYear.name(ofMonth: 12, in: 2026, locale: thai).contains("2026"))
    #expect(PhotoSource.year(2026).title == "2026")
  }

  @Test func ratingsBestFirstAndInWords() {
    #expect(PhotoSource.ratings.map(\.title) == ["5 Stars", "4 Stars or More", "3 Stars or More", "2 Stars or More", "1 Star or More"])
  }

  @Test func whatAPhotoIsListedWith() async throws {
    let all = Dictionary(uniqueKeysWithValues: await photos(.all).map { (n($0), $0) })
    #expect(all[0]?.marks.flag == .reject && all[5]?.marks.flag == .pick && all[1]?.marks.flag == PhotoFlag.none)
    #expect(all[4]?.marks == PhotoMarks(stars: 4, flag: .none, labels: [.red, .blue]))
    // the starting edit, darktable's presets, is not the user's
    #expect(all[11]?.isEdited == true && all[1]?.isEdited == false && all[2]?.isEdited == false)
    #expect(all[100]?.captured == nil && all[101]?.captured == Self.now - 50 * 86400)
    #expect(all[101]?.added == Self.now - 86400)
    #expect(all[1]?.name == "P99999.ARW" && all[1]?.folder == Self.first + 1)
  }

  @Test func byCaptureTimeThenName() async {
    let up = await photos(.all), down = await photos(.all, PhotoOrder(descending: true))
    // without a time first, as darktable has it; one of two at a time by name
    #expect(up.prefix(30).allSatisfy { $0.captured == nil })
    #expect(up.last.map(n) == 1 && down.first.map(n) == 1)
    #expect(zip(up, up.dropFirst()).allSatisfy {
      let (a, b) = ($0.captured ?? .distantPast, $1.captured ?? .distantPast)
      return a < b || a == b && ($0.name, $0.version) < ($1.name, $1.version)
    })
    #expect(zip(down, down.dropFirst()).allSatisfy {
      let (a, b) = ($0.captured ?? .distantPast, $1.captured ?? .distantPast)
      return a > b || a == b && ($0.name > $1.name || $0.name == $1.name && $0.version < $1.version)
    })
  }

  @Test func byNameAddedAndStars() async {
    let name = await photos(.all, PhotoOrder(key: .name))
    // a photo's duplicates after it, in both directions
    let last = Self.count - 1
    #expect(name.count > 3 && name.map(\.name) == name.map(\.name).sorted())
    #expect(name.filter { $0.name == "P\(100000 - last).ARW" }.map(\.version) == [0, 1, 2])
    #expect(await photos(.all, PhotoOrder(key: .name, descending: true)).filter { $0.name == "P\(100000 - last).ARW" }.map(\.version) == [0, 1, 2])

    let added = await photos(.all, PhotoOrder(key: .added, descending: true)).compactMap(\.added)
    #expect(added.count == Self.count + 2 && added == added.sorted(by: >))

    let stars = await photos(.all, PhotoOrder(key: .stars, descending: true))
    let ranks = stars.map { $0.marks.flag == .reject ? -1 : $0.marks.stars }
    #expect(ranks == ranks.sorted(by: >) && ranks.first == 5 && ranks.last == -1)
  }

  // the way a photo opened in the app is listed
  @Test func anOpenedPhoto() async throws {
    let path = Fixture.raw
    let s = try #require(Fixture.engine.open(path: path))
    func listed() async -> LibraryPhoto? { await PhotoLibrary.photos(in: .recentlyAdded).first { $0.id == s.libraryID } }
    let new = try #require(await listed())
    #expect(new.name == (path as NSString).lastPathComponent && !new.isEdited && new.marks == PhotoMarks())
    #expect(abs(try #require(new.added).timeIntervalSinceNow) < 60)
    #expect(new.captured != nil)
    #expect(s.set(op: "exposure", field: "exposure", value: 1) && s.save())
    #expect(PhotoMarks(stars: 3, flag: .pick, labels: []).write(image: s.libraryID))
    let now = try #require(await listed())
    #expect(now.isEdited && now.marks.flag == .pick && now.marks.stars == 3)
    #expect(await PhotoLibrary.photos(in: .picked).contains { $0.id == s.libraryID })
    let folder = try #require(await PhotoLibrary.folders().first { $0.id == new.folder })
    #expect(folder.path == (path as NSString).deletingLastPathComponent)
    let row = SavedFolder(path: folder.path, count: 1, folders: [folder.id])
    #expect(await PhotoLibrary.states(of: [row]) == [row.id: .present])
  }

  @Test func aFileThatIsNotThere() throws {
    let volumes = Fixture.scratch.appending(path: "Volumes-\(UUID())")
    try FileManager.default.createDirectory(at: volumes.appending(path: "Card/DCIM"), withIntermediateDirectories: true)
    func state(_ path: String) -> FileState { FileState(path: volumes.path + path, volumes: volumes.path) }
    #expect(state("/Card/DCIM") == .present && state("/Card/DCIM/a.arw") == .missing)
    #expect(state("/Other/DCIM/a.arw") == .offline)
    #expect(FileState(path: "/made/up") == .missing)
  }
}
