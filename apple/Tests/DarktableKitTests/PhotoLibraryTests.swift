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
    #expect(mine.map(\.name) == ["shoot 2", "shoot 9", "shoot 10"])
    #expect(mine.map(\.count) == [1002, 1000, 1000])
    #expect(await PhotoLibrary.states(of: mine).values.allSatisfy { $0 == .missing })
  }

  @Test func countsAreTheListsLengths() async {
    let sources = [PhotoSource.all, .picked, .rejected, .recentlyAdded, .folder(Self.first)] + PhotoSource.ratings
    // other tests add photos to the library meanwhile
    var counted: [PhotoSource: Int] = [:], listed = counted
    for _ in 0..<1000 where counted.isEmpty || counted != listed {
      counted = await PhotoLibrary.counts(of: sources, now: Self.now)
      for source in sources { listed[source] = await PhotoLibrary.photos(in: source, now: Self.now).count }
    }
    #expect(counted == listed)
    // of the made-up ones alone: a rejected one that has the tag is not picked
    #expect((counted[.picked] ?? 0) >= 514 && (counted[.rejected] ?? 0) >= 429 && counted[.folder(Self.first)] == 1000)
  }

  @Test func sources() async {
    #expect(await photos(.all).count == Self.count + 2)
    let picked = await photos(.picked), rejected = await photos(.rejected)
    #expect(Set(picked.map(n)) == Set((0..<Self.count).filter { $0 % 5 == 0 && $0 % 7 != 0 }))
    #expect(Set(rejected.map(n)) == Set((0..<Self.count).filter { $0 % 7 == 0 }))
    // rejected ones stay in the lists
    #expect(Set((await photos(.folder(Self.first + 1))).map(n)) == Set((0..<Self.count).filter { $0 % 3 == 1 }))
    #expect(Set((await photos(.recentlyAdded)).map(n)) == Set((0..<Self.count).filter { $0 / 100 <= 30 }
                                                               + [Self.count + 1, Self.count + 2]))
    #expect(await photos(.folder(Self.first + 3)).isEmpty)
  }

  // a rejected photo keeps its stars, and is in no rating
  @Test(arguments: 1...5) func rated(stars: Int) async {
    #expect(Set(await photos(.rated(stars)).map(n)) == Set((0..<Self.count).filter { $0 % 6 >= stars && $0 % 7 != 0 }))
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
    #expect(await PhotoLibrary.states(of: [folder]) == [folder.id: .present])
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
