import Darwin
import Foundation
import Synchronization
import Testing
@testable import DarktableKit

/// the Mac's disk, with folders that act as disks of their own, and that fail
/// when told to
final class FailingDisk: CopyDisk {
  struct State {
    var gone: Set<String> = []
    /// bytes a folder still takes
    var room: [String: Int] = [:]
    /// what reading a file by its name comes to, after so many bytes
    var unreadable: [String: (after: Int, code: Int32)] = [:]
    /// a byte that is written wrong, in files that go to this folder
    var garbles: String?
    var flushFails: String?
    var flushError = EIO
    /// everything done but reading
    var changed: [String] = []
    /// before each write: which one it is
    var writes = 0
    var onWrite: (@Sendable (Int, FailingDisk) -> Void)?
    var onRead: (@Sendable (String, FailingDisk) -> Void)?
  }
  let state = Mutex(State())
  let mac = MacDisk()
  let volumes: [String]

  init(volumes: [URL]) { self.volumes = volumes.map(\.path) }

  func pull(_ folder: URL) { state.withLock { _ = $0.gone.insert(folder.path) } }
  func plug(_ folder: URL) { state.withLock { _ = $0.gone.remove(folder.path) } }
  var changed: [String] { state.withLock { $0.changed } }

  private func volume(_ path: String) -> Int? { volumes.firstIndex { path == $0 || path.hasPrefix($0 + "/") } }
  private func check(_ path: String) throws(DiskError) {
    if state.withLock({ s in s.gone.contains { path == $0 || path.hasPrefix($0 + "/") } }) { throw DiskError(ENXIO) }
  }
  private func note(_ path: String) { state.withLock { $0.changed.append(path) } }

  func facts(_ path: String) throws(DiskError) -> FileFacts? {
    do throws(DiskError) { try check(path) } catch { return nil }
    guard var facts = try mac.facts(path) else { return nil }
    facts.volume = volume(path).map { $0 + 1_000_000 } ?? facts.volume
    return facts
  }
  func names(in folder: String) throws(DiskError) -> [String] { try check(folder); return try mac.names(in: folder) }
  func makeFolder(_ path: String) throws(DiskError) { try check(path); note(path); try mac.makeFolder(path) }
  func open(_ path: String) throws(DiskError) -> any DiskReader {
    try check(path)
    return Reader(try mac.open(path), path, self)
  }
  func create(_ temporary: TemporaryFile) throws(DiskError) -> any DiskWriter {
    try check(temporary.path)
    note(temporary.path)
    return Writer(try mac.create(temporary), temporary.path, self)
  }
  func name(_ temporary: TemporaryFile, _ path: String) throws(DiskError) {
    try check(path)
    note(path)
    try mac.name(temporary, path)
  }
  func remove(_ temporary: TemporaryFile) {
    note(temporary.path)
    if (try? check(temporary.path)) != nil { mac.remove(temporary) }
  }
  func flush(_ folder: String) throws(DiskError) {
    try check(folder)
    let (bad, code) = state.withLock { ($0.flushFails, $0.flushError) }
    if let bad, folder.hasPrefix(bad) { throw DiskError(code) }
  }
  func flushAll(_ folder: String) throws(DiskError) { try flush(folder) }

  private final class Reader: DiskReader {
    let reader: any DiskReader, path: String, disk: FailingDisk
    var count = 0
    init(_ reader: any DiskReader, _ path: String, _ disk: FailingDisk) { (self.reader, self.path, self.disk) = (reader, path, disk) }
    func read(into buffer: UnsafeMutableRawBufferPointer) throws(DiskError) -> Int {
      disk.state.withLock { $0.onRead }?(path, disk)
      try disk.check(path)
      let fails = disk.state.withLock { $0.unreadable[(path as NSString).lastPathComponent] }
      if let fails, count >= fails.after { throw DiskError(fails.code) }
      // small pieces, so that there is a middle
      let some = UnsafeMutableRawBufferPointer(rebasing: buffer[..<min(buffer.count, 1000)])
      let read = try reader.read(into: some)
      count += read
      return read
    }
    func close() { reader.close() }
  }

  private final class Writer: DiskWriter {
    let writer: any DiskWriter, path: String, disk: FailingDisk
    init(_ writer: any DiskWriter, _ path: String, _ disk: FailingDisk) { (self.writer, self.path, self.disk) = (writer, path, disk) }
    func write(_ bytes: UnsafeRawBufferPointer) throws(DiskError) {
      let (count, tell) = disk.state.withLock { s in s.writes += 1; return (s.writes, s.onWrite) }
      tell?(count, disk)
      try disk.check(path)
      let isFull = disk.state.withLock { s in
        guard let folder = s.room.keys.first(where: { path.hasPrefix($0) }) else { return false }
        s.room[folder]! -= bytes.count
        return s.room[folder]! < 0
      }
      if isFull { throw DiskError(ENOSPC) }
      var data = Data(bytes)
      if let garbles = disk.state.withLock({ $0.garbles }), path.hasPrefix(garbles) { data[data.count / 2] ^= 1 }
      let result = data.withUnsafeBytes { bytes in Result { () throws(DiskError) in try writer.write(bytes) } }
      try result.get()
    }
    func finish(modified: Date) throws(DiskError) { try disk.check(path); try writer.finish(modified: modified) }
    func close() { writer.close() }
  }
}

struct CardCopyTests {
  let root = emptyFolder("card-copy")
  let card, mac, backup: URL
  let disk: FailingDisk

  init() {
    (card, mac, backup) = (root.appending(path: "card"), root.appending(path: "mac"), root.appending(path: "backup"))
    for folder in [card, mac, backup] { try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    disk = FailingDisk(volumes: [card, mac, backup])
  }

  /// 5000 bytes, which differ by the seed
  func bytes(_ seed: Int, _ count: Int = 5000) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed &* 7 &+ $0 / 256) }) }

  @discardableResult func put(_ name: String, _ seed: Int, in folder: URL? = nil) -> Data {
    let url = (folder ?? card).appending(path: name)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = bytes(seed)
    try! data.write(to: url)
    return data
  }

  func files() -> CardFiles {
    let files = CardFiles(in: [card], time: { ($0 as NSString).lastPathComponent.hasPrefix("undated") ? nil : "2026:12:24 23:59:59" })
    // the tests' folder is on no card
    let card = Card(root: card.path, name: "CARD")
    return CardFiles(groups: files.groups.map { CardGroup(card: card, stem: $0.stem, files: $0.files, day: $0.day, isDated: $0.isDated) })
  }

  func copy(by organize: CardOrganize = .oneFolder, backup: Bool = false, isCanceled: @escaping () -> Bool = { false },
            arrived: @escaping ([String]) -> Void = { _ in }) -> CardReport {
    CardCopy(disk: disk, isCanceled: isCanceled, arrived: { arrived($0); return AddReport() })
      .run(files().groups, by: organize, to: mac.path, backup: backup ? self.backup.path : nil)
  }

  /// every file below, hidden ones too, and what is in it
  func there(_ folder: URL) -> [String: Data] {
    var found: [String: Data] = [:]
    for case let name as String in FileManager.default.enumerator(atPath: folder.path)! {
      let url = folder.appending(path: name)
      if let data = try? Data(contentsOf: url) { found[name] = data }
    }
    return found
  }

  /// whatever happened: the card is as it was, nothing was even tried there,
  /// and what is on the other disks is whole
  func expectSafe(_ before: [String: Data], _ here: SourceLocation = #_sourceLocation) {
    #expect(there(card) == before, sourceLocation: here)
    #expect(disk.changed.allSatisfy { !$0.hasPrefix(card.path) }, sourceLocation: here)
    let whole = Set(before.values)
    for folder in [mac, backup] {
      for (name, data) in there(folder) {
        #expect(whole.contains(data), "\(name) is not whole", sourceLocation: here)
        #expect(!name.contains(".partial"), sourceLocation: here)
      }
    }
  }

  // MARK: a good copy

  @Test func everythingArrivesInBothPlaces() throws {
    let (a, j, x) = (put("DCIM/100/A.ARW", 1), put("DCIM/100/A.JPG", 2), put("DCIM/100/A.ARW.xmp", 3))
    let b = put("DCIM/101/undatedB.ARW", 4)
    let old = Date(timeIntervalSince1970: 1_700_000_000.5)
    try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: card.appending(path: "DCIM/101/undatedB.ARW").path)
    let before = there(card)
    var arrived: [String] = []
    let report = copy(by: .byDate, backup: true, arrived: { arrived += $0 })
    let day = CaptureDay(old).folder
    let want = ["2026/2026-12-24/A.ARW": a, "2026/2026-12-24/A.JPG": j, "2026/2026-12-24/A.ARW.xmp": x, "\(day)/undatedB.ARW": b]
    #expect(there(mac) == want && there(backup) == want)
    #expect(report.copied == 4 && report.backedUp == 4 && report.undated == 1 && report.notBackedUp == 0)
    #expect(report.isSafeToEject && report.isBackupOnDisk && report.stop == nil && report.failures.isEmpty)
    // photos, by their paths on the Mac
    #expect(arrived == ["A.ARW", "A.JPG"].map { "\(mac.path)/2026/2026-12-24/\($0)" } + ["\(mac.path)/\(day)/undatedB.ARW"])
    let kept = try FileManager.default.attributesOfItem(atPath: "\(mac.path)/\(day)/undatedB.ARW")[.modificationDate] as? Date
    #expect(abs(kept!.timeIntervalSince(old)) < 0.01)
    expectSafe(before)
  }

  @Test func whatIsThereIsSkippedAndAnotherIsNumbered() {
    let (a, j, x, b) = (put("1/A.ARW", 1), put("1/A.JPG", 2), put("1/A.ARW.xmp", 3), put("2/A.JPG", 4))
    let before = there(card)
    // another JPEG of that name is in the way of all three
    let other = put("A.JPG", 9, in: mac)
    let first = copy(backup: true)
    #expect(there(mac) == ["A.JPG": other, "A-2.ARW": a, "A-2.JPG": j, "A-2.ARW.xmp": x, "A-3.JPG": b])
    // the backup has the names the Mac has
    #expect(there(backup) == ["A-2.ARW": a, "A-2.JPG": j, "A-2.ARW.xmp": x, "A-3.JPG": b])
    #expect(first.isSafeToEject && first.copied == 4 && first.skipped == 0)
    // again: nothing new
    let had = there(mac), again = copy(backup: true)
    #expect(there(mac) == had && again.copied == 0 && again.skipped == 4 && again.backupSkipped == 4 && again.isSafeToEject)
    #expect(again.notBackedUp == 0 && there(card) == before)
  }

  @Test func aRawAndAnothersJPEGAreNoPair() {
    let (a, b) = (put("1/A.ARW", 1), put("2/A.JPG", 2))
    #expect(copy().isSafeToEject)
    #expect(there(mac) == ["A.ARW": a, "A-2.JPG": b])
    #expect(copy().skipped == 2 && there(mac).count == 2)
  }

  @Test func editsMadeOnTheMacStay() {
    let a = put("A.ARW", 1)
    put("A.ARW.xmp", 2)
    #expect(copy().isSafeToEject)
    let edits = put("A.ARW.xmp", 8, in: mac), report = copy()
    #expect(there(mac) == ["A.ARW": a, "A.ARW.xmp": edits])
    #expect(report.failures.map(\.name) == ["A.ARW.xmp"] && !report.isSafeToEject)
  }

  @Test func editsOfAPhotoThatIsGoneAreNotTakenForIt() {
    let a = put("A.ARW", 1), edits = put("A.ARW.xmp", 8, in: mac)
    #expect(copy().isSafeToEject)
    #expect(there(mac) == ["A.ARW.xmp": edits, "A-2.ARW": a])
  }

  @Test func whatACrashLeftIsClearedAndTheRestCopied() {
    let (a, b) = (put("A.ARW", 1), put("B.ARW", 2))
    put("A.ARW", 1, in: mac)
    // no process has this number
    let left = ".darkroom-copy-99999999-\(UUID().uuidString).partial"
    put(left, 5, in: mac)
    // one that another running copy writes, and one the user made
    let live = ".darkroom-copy-1-\(UUID().uuidString).partial"
    put(live, 6, in: mac)
    put(".darkroom-copy-mine.partial", 7, in: mac)
    let report = copy()
    #expect(report.isSafeToEject && report.copied == 1 && report.skipped == 1)
    #expect(there(mac) == ["A.ARW": a, "B.ARW": b, live: bytes(6), ".darkroom-copy-mine.partial": bytes(7)])
    #expect(!PhotoFiles.isPhotoName(left) && PhotoFiles(in: [mac]).paths.count == 2)
  }

  // MARK: what goes wrong

  @Test func anUnreadableFileStopsNothing() {
    let a = put("A.ARW", 1), j = put("B.JPG", 3), c = put("C.ARW", 5)
    put("B.ARW", 2)
    put("B.ARW.xmp", 4)
    let before = there(card)
    disk.state.withLock { $0.unreadable["B.ARW"] = (2000, EIO) }
    let report = copy(backup: true)
    #expect(there(mac) == ["A.ARW": a, "B.JPG": j, "C.ARW": c] && there(backup) == there(mac))
    #expect(report.failures.map(\.name) == ["B.ARW", "B.ARW.xmp"] && !report.isSafeToEject && report.stop == nil)
    #expect(report.notBackedUp == 2 && report.copied == 3)
    expectSafe(before)
  }

  @Test func aByteThatChangedOnTheWayIsFound() {
    put("A.ARW", 1)
    let before = there(card)
    disk.state.withLock { $0.garbles = mac.path }
    let report = copy(backup: true)
    #expect(there(mac).isEmpty && there(backup).count == 1)
    #expect(report.failures.count == 1 && !report.isSafeToEject && report.backedUp == 1)
    // of the backup, it is no reason to keep the card
    disk.state.withLock { $0.garbles = backup.path }
    try? FileManager.default.removeItem(at: backup.appending(path: "A.ARW"))
    let second = copy(backup: true)
    #expect(second.isSafeToEject && second.notBackedUp == 1 && second.backupFailures.count == 1)
    expectSafe(before)
  }

  @Test(arguments: [3, 7, 12]) func theCardIsPulledOut(at write: Int) {
    for (i, name) in ["A.ARW", "B.ARW", "C.ARW"].enumerated() { put(name, i) }
    let before = there(card), card = card
    disk.state.withLock { $0.onWrite = { count, disk in if count == write { disk.pull(card) } } }
    let report = copy(backup: true)
    #expect(report.stop == .cardGone && !report.isSafeToEject)
    #expect(report.copied + report.left == 3 && report.copied == there(mac).count && there(backup) == there(mac))
    disk.plug(card)
    disk.state.withLock { $0.onWrite = nil }
    let rest = copy(backup: true)
    #expect(rest.isSafeToEject && rest.skipped == report.copied && there(mac) == before && there(backup) == before)
    expectSafe(before)
  }

  @Test func theBackupIsPulledOut() {
    for (i, name) in ["A.ARW", "B.ARW", "C.ARW", "D.ARW"].enumerated() { put(name, i) }
    let before = there(card), backup = backup
    // five pieces a file, to each of two places
    disk.state.withLock { $0.onWrite = { count, disk in if count == 15 { disk.pull(backup) } } }
    let report = copy(backup: true)
    #expect(there(mac) == before && report.isSafeToEject && report.copied == 4)
    #expect(report.backedUp == 1 && report.notBackedUp == 3 && report.backupTrouble == .gone && !report.isBackupOnDisk)
  }

  @Test func theBackupIsNotThereOrIsTheSameFolder() {
    let a = put("A.ARW", 1)
    disk.pull(backup)
    let report = copy(backup: true)
    #expect(report.isSafeToEject && report.notBackedUp == 1 && report.backupTrouble == .gone && there(mac) == ["A.ARW": a])
    let same = CardCopy(disk: disk).run(files().groups, by: .oneFolder, to: mac.path, backup: mac.path + "/")
    #expect(same.isSafeToEject && same.backedUp == 0 && same.notBackedUp == 1 && same.backupTrouble == .sameFolder)
  }

  @Test func aFullDisk() {
    for (i, name) in ["A.ARW", "B.ARW", "C.ARW"].enumerated() { put(name, i) }
    let before = there(card)
    disk.state.withLock { $0.room = [backup.path: 7000] }
    let one = copy(backup: true)
    #expect(one.isSafeToEject && one.copied == 3 && one.backedUp == 1 && one.notBackedUp == 2 && one.backupTrouble == .full)
    for name in before.keys { try? FileManager.default.removeItem(at: mac.appending(path: name)) }
    disk.state.withLock { $0.room = [mac.path: 7000] }
    let two = copy()
    #expect(!two.isSafeToEject && two.copied == 1 && two.stop == .diskFull && two.failures.count == 1 && two.left == 1)
    expectSafe(before)
  }

  @Test func theMacsDiskGoes() {
    for (i, name) in ["A.ARW", "B.ARW"].enumerated() { put(name, i) }
    let before = there(card), mac = mac
    disk.state.withLock { $0.onWrite = { count, disk in if count == 7 { disk.pull(mac) } } }
    let report = copy()
    #expect(report.stop == .diskGone && !report.isSafeToEject && !report.isOnDisk && report.copied == 1)
    #expect(there(card) == before)
  }

  @Test func aDiskThatCannotConfirmIsNotSafe() {
    put("A.ARW", 1)
    disk.state.withLock { $0.flushFails = mac.path }
    let report = copy(backup: true)
    #expect(!report.isSafeToEject && report.copied == 0 && report.failures.count == 1 && report.backedUp == 1)
  }

  // a network share may have no call that says so: the copies are there, and
  // read back right, but nothing vouches that they are on its disk
  @Test(arguments: [ENOTSUP, EOPNOTSUPP, EINVAL, ENOTTY, ENOSYS]) func aDiskThatHasNoWayToConfirmHasTheCopies(code: Int32) {
    put("A.ARW", 1)
    disk.state.withLock { ($0.flushFails, $0.flushError) = (mac.path, code) }
    let report = copy()
    #expect(report.copied == 1 && report.failures.isEmpty && !report.isOnDisk && !report.isSafeToEject)
  }

  @Test(arguments: [0, 4, 8, 20, 33]) func cancelLeavesWholeFiles(after reads: Int) {
    for (i, name) in ["A.ARW", "A.ARW.xmp", "B.ARW"].enumerated() { put(name, i) }
    let before = there(card), count = Mutex(0)
    disk.state.withLock { $0.onRead = { _, _ in count.withLock { $0 += 1 } } }
    var arrived: [String] = []
    let report = copy(backup: true, isCanceled: { count.withLock { $0 } > reads }, arrived: { arrived += $0 })
    #expect(report.stop == .canceled && !report.isSafeToEject && report.copied == there(mac).count)
    #expect(report.copied + report.left == 3)
    // a photo does not come without its edits
    #expect(arrived.isEmpty || there(mac)["A.ARW.xmp"] != nil)
    expectSafe(before)
    let rest = copy(backup: true)
    #expect(rest.isSafeToEject && there(mac) == before && there(backup) == before)
  }

  @Test func theCardGivesOtherDataEachTime() {
    // it is read once to compare it with what is there, and then to copy
    let name = "A.ARW", path = card.appending(path: name)
    put(name, 1)
    put(name, 1, in: mac)
    let other = bytes(2), count = Mutex(0)
    disk.state.withLock {
      $0.onRead = { read, _ in
        guard read == path.path, count.withLock({ $0 += 1; return $0 }) == 7 else { return }
        try! other.write(to: path)
      }
    }
    let report = copy(backup: true)
    #expect(report.isSafeToEject && report.notBackedUp == 1 && report.backupFailures.count == 1 && there(backup).isEmpty)
  }

  @Test func theRoomItTakes() {
    put("1/A.ARW", 1)
    put("1/B.ARW", 2)
    let groups = files().groups
    #expect(CardRoom.needed(for: groups, by: .oneFolder, in: mac.path) == 2 * 131072)
    put("A.ARW", 1, in: mac)
    #expect(CardRoom.needed(for: groups, by: .oneFolder, in: mac.path) == 131072)
    #expect(CardRoom.needed(for: groups, by: .byDate, in: mac.path) == 2 * 131072)
    #expect((CardRoom.free(at: mac.path) ?? 0) > 0 && CardRoom.free(at: "/not/there") == nil)
  }
}
