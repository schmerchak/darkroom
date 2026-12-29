import Foundation
import Observation

/// what the sidebar lists and which of it is chosen, and the photos that
/// has. the library is read on a worker: the main thread gets lists ready to
/// show, and the last one stays until then
@MainActor @Observable
public final class LibraryBrowser {
  /// where it reads from: the library, but in tests
  struct Reader: Sendable {
    var folders: @Sendable () async -> [SavedFolder]
    var states: @Sendable ([SavedFolder]) async -> [SavedFolder.ID: FileState]
    var photos: @Sendable (PhotoSource, PhotoOrder) async -> [LibraryPhoto]
    var counts: @Sendable ([PhotoSource]) async -> [PhotoSource: Int]
    var albums: @Sendable () async -> [PhotoAlbum] = { [] }
    var years: @Sendable () async -> [PhotoYear] = { [] }

    static func library(_ saved: SavedFolders) -> Reader {
      Reader(folders: { await PhotoLibrary.rows(of: saved) }, states: { await PhotoLibrary.states(of: $0) },
             photos: { await PhotoLibrary.photos(in: $0, by: $1) },
             counts: { await PhotoLibrary.counts(of: $0) }, albums: { await PhotoLibrary.albums() },
             years: { await PhotoLibrary.years() })
    }
  }

  /// the sidebar's row, by name in the user's defaults: a folder by its path
  /// and an album by its name, as another library has other ids
  public static let selectionKey = "librarySelection"

  public private(set) var folders: [SavedFolder] = []
  public private(set) var albums: [PhotoAlbum] = []
  /// those photos were captured in, the latest first
  public private(set) var years: [PhotoYear] = []
  /// whose months show
  public private(set) var openYears: Set<Int> = []
  /// of folders with the same name, by path (FolderNames)
  public private(set) var details: [String: String] = [:]
  /// whether a folder can be read now, once its disk has told
  public private(set) var states: [SavedFolder.ID: FileState] = [:]
  /// of the sources of Library and Ratings
  public private(set) var counts: [PhotoSource: Int] = [:]
  public private(set) var selection = PhotoSource.all
  /// the photos added last, once some were
  public private(set) var lastImport: PhotoSource?
  /// the library was read
  public private(set) var isLoaded = false
  public private(set) var list = PhotoList()

  /// the list is another, or has photos more or less or in another order; or
  /// only the marks of these are other, or their proportions
  public enum Change: Equatable, Sendable {
    case source, photos
    case marks([Int])
    case shapes([Int])
  }
  /// of the list's photos, those to be measured (PhotoLibrary.measure)
  @ObservationIgnored public private(set) var unmeasured: [Int] = []
  @ObservationIgnored public var onChange: ((Change) -> Void)?
  /// returns once the marks given so far are written
  @ObservationIgnored public var marksWritten: () async -> Void = {}

  /// one for all that the sidebar lists
  public private(set) var order: PhotoOrder
  /// what the list was sorted by; nil: it is to be sorted anew
  @ObservationIgnored private var sorted: PhotoOrder?
  @ObservationIgnored private let reader: Reader
  @ObservationIgnored private let defaults: UserDefaults
  /// culling fast, the library is read again once it pauses
  @ObservationIgnored private let pause: Duration
  /// counts the lists asked for: a later one makes those before it void
  @ObservationIgnored private var asked = 0
  /// what the last list shown was of
  @ObservationIgnored private var listed: PhotoSource?
  @ObservationIgnored private var waiting: Task<Void, Never>?
  /// marks given since the library was last read, by photo, with the number of
  /// the change: a list read before they were written does not have them
  @ObservationIgnored private var given: [Int: (marks: PhotoMarks, serial: Int)] = [:]
  @ObservationIgnored private var serial = 0
  /// proportions measured since then, likewise
  @ObservationIgnored private var shapes: [Int: (aspect: Double, serial: Int)] = [:]
  /// photos on their way out of the library, or gone: no list has them
  @ObservationIgnored private var hidden: Set<Int> = []
  /// the date that was chosen as its last photo went, or the folder or album
  /// that was removed, as it is stored. until another row is chosen
  @ObservationIgnored private var left: String?

  public convenience init(_ saved: SavedFolders) { self.init(reader: .library(saved)) }

  init(reader: Reader, defaults: UserDefaults = .standard, pause: Duration = .milliseconds(200)) {
    (self.reader, self.defaults, self.pause) = (reader, defaults, pause)
    order = PhotoOrder(stored: defaults.string(forKey: PhotoOrder.storeKey)) ?? PhotoOrder()
  }

  /// the user sorts, by the same as before too: photos rated since then went
  /// on in their places
  public func sort(by order: PhotoOrder) async {
    if self.order != order { self.order = order }
    defaults.set(order.stored, forKey: PhotoOrder.storeKey)
    sorted = nil
    await readPhotos()
  }

  /// a row of the sidebar was chosen. returns once its photos are listed, or
  /// another was chosen
  public func choose(_ source: PhotoSource, by order: PhotoOrder? = nil) async {
    if let order { self.order = order }
    left = nil
    if selection != source {
      selection = source
      store()
    }
    await readPhotos()
  }

  /// the sidebar's first section
  public var libraryRows: [PhotoSource] { [.all, .picked, .rejected, .recentlyAdded] + (lastImport.map { [$0] } ?? []) }

  /// a source's name for the user
  public func title(of source: PhotoSource) -> String {
    if case .folder(let path) = source { return folders.first { $0.path == path }?.name ?? "" }
    return album(source)?.name ?? source.title
  }

  /// nil: another source, or no row of the sidebar
  public func folder(_ source: PhotoSource) -> SavedFolder? {
    guard case .folder(let path) = source else { return nil }
    return folders.first { $0.path == path }
  }

  /// the library has no photo at all; false until that is known
  public var isEmpty: Bool { list.photos.isEmpty && counts[.all] == 0 }

  /// what to show of photos that were added: the folder that was asked for, or
  /// what is new, or else the smallest folder of the sidebar that has them all
  public func source(of report: AddReport) -> PhotoSource? {
    if !report.wasFound, let source = report.source { return source }
    guard !report.folders.isEmpty else { return nil }
    return folders.filter { report.folders.isSubset(of: $0.folders) }.min { $0.count < $1.count }?.source ?? (report.wasFound ? .recentlyAdded : nil)
  }

  public func album(_ source: PhotoSource) -> PhotoAlbum? {
    guard case .album(let id) = source else { return nil }
    return albums.first { $0.id == id }
  }

  private func store() { defaults.set(name(of: selection), forKey: Self.selectionKey) }

  private func name(of source: PhotoSource) -> String {
    switch source {
    case .all: "all"
    case .picked: "picked"
    case .rejected: "rejected"
    case .recentlyAdded: "recentlyAdded"
    case .rated(let stars): "rated:\(stars)"
    case .year(let year): "year:\(year)"
    case .month(let year, let month): "month:\(year)-\(month)"
    case .folder(let path): "folder:\(path)"
    case .album(let id): albums.first { $0.id == id }.map { "album:\($0.name)" } ?? "all"
    case .added: "lastImport"
    // a launch reads no folder of this Mac: macOS might ask about it
    case .mac: "all"
    }
  }

  /// nil: a folder, an album or a date the library does not have
  private func named(_ name: String?) -> PhotoSource? {
    switch name {
    case "picked": .picked
    case "rejected": .rejected
    case "recentlyAdded": .recentlyAdded
    case "lastImport": lastImport ?? .all
    case let name? where name.hasPrefix("rated:"): PhotoSource.ratings.first { self.name(of: $0) == name }
    case let name? where name.hasPrefix("year:") || name.hasPrefix("month:"):
      years.flatMap { [$0.source] + $0.months.map(\.source) }.first { self.name(of: $0) == name }
    case let name? where name.hasPrefix("folder:"):
      folders.first { $0.path == name.dropFirst(7) }?.source
    case let name? where name.hasPrefix("album:"):
      albums.first { $0.name == name.dropFirst(6) }.map { .album($0.id) }
    default: .all
    }
  }

  /// another import is the last one: its photos take the place of those of
  /// the one before, where they are listed. load() follows
  public func imported(_ source: PhotoSource) {
    lastImport = source
    if case .added = selection { selection = source }
  }

  /// reads the library, at a launch and when something was added to it
  public func load() async {
    let (folders, details) = await Self.named(reader.folders)
    let albums = await reader.albums()
    let years = await reader.years()
    // as it was called until now
    let last = name(of: selection)
    if self.folders != folders { self.folders = folders }
    if self.details != details { self.details = details }
    if self.albums != albums { self.albums = albums }
    if self.years != years { self.years = years }
    if !isLoaded {
      selection = named(defaults.string(forKey: Self.selectionKey)) ?? .all
      showSelectedMonth()
      isLoaded = true
    } else if !hasSelected {
      // it is gone from the library
      left = last
      selection = .all
      store()
    } else if let left, let back = named(left) {
      // its photos were brought back, or the album was
      self.left = nil
      selection = back
      showSelectedMonth()
      store()
    } else if case .album = selection, last != name(of: selection) {
      store()
    }
    await readPhotos()
    await count()
    await readStates()
  }

  /// a year of Date shows its months, or no longer does
  public func setOpen(_ open: Bool, year: Int) {
    guard openYears.contains(year) != open else { return }
    if open { openYears.insert(year) } else { openYears.remove(year) }
  }

  /// it was not chosen by its row, whose year may be closed
  private func showSelectedMonth() {
    if case .month(let year, _) = selection { setOpen(true, year: year) }
  }

  /// the library has the row that is chosen
  private var hasSelected: Bool {
    switch selection {
    case .folder(let path): folders.contains { $0.path == path }
    case .album(let id): albums.contains { $0.id == id }
    case .year(let year): years.contains { $0.year == year }
    case .month(let year, let month): years.contains { $0.year == year && $0.months.contains { $0.month == month } }
    default: true
    }
  }

  private nonisolated static func named(_ read: @Sendable () async -> [SavedFolder]) async -> ([SavedFolder], [String: String]) {
    let folders = await read()
    return (folders, FolderNames.details(of: folders.map(\.path)))
  }

  /// whether the folders can be read, again: a disk was connected or taken
  /// off. a disk that does not answer holds up only this
  public func readStates() async {
    let states = await reader.states(folders)
    if self.states != states { self.states = states }
  }

  /// photos were measured: they have these proportions
  public func measured(_ aspects: [Int: Double]) {
    serial += 1
    var changed: [Int] = []
    for (photo, aspect) in aspects {
      shapes[photo] = (aspect, serial)
      // whoever watches the list is told of every write, a change or not
      if list.lacks(aspect: aspect, of: photo), list.set(aspect: aspect, of: photo) { changed.append(photo) }
    }
    unmeasured.removeAll { aspects[$0] != nil }
    if !changed.isEmpty { onChange?(.shapes(changed)) }
  }

  /// photos of the folder looked at are in the library now. a list on its way
  /// is from before: load() follows
  public func admitted(_ photos: [Int: PhotoAdmission.Admitted]) {
    asked += 1
    guard list.photos.contains(where: { photos[$0.id] != nil }) else { return }
    list = list.with(photos)
    onChange?(.photos)
  }

  /// the folder looked at has other files
  public func filesChanged() async { await readPhotos() }

  /// photos are to go: they leave the list at once. load() follows as they did
  public func hide(_ photos: [Int]) {
    hidden.formUnion(photos)
    guard list.photos.contains(where: { hidden.contains($0.id) }) else { return }
    list = PhotoList(list.photos.filter { !hidden.contains($0.id) }, after: list)
    onChange?(.photos)
  }

  /// they stay, or are back: load() follows
  public func unhide(_ photos: [Int]) { hidden.subtract(photos) }
  public func hides(_ photo: Int) -> Bool { hidden.contains(photo) }

  private func count() async {
    let counts = await reader.counts(libraryRows + PhotoSource.ratings)
    if self.counts != counts { self.counts = counts }
  }

  private func readPhotos() async {
    asked += 1
    let mine = asked, source = selection, order = order, since = serial, hidden = hidden
    let last = list
    let isSame = listed == source
    let given = given.mapValues(\.marks), keepsOrder = order.key == .stars && sorted == order
    let (made, change, unmeasured) = await Self.made(reader, source, order, after: isSame ? last : nil, keepsOrder: keepsOrder, given: given, hidden: hidden)
    guard mine == asked else { return }
    // some are to go, or came back, since
    guard hidden == self.hidden else { return await readPhotos() }
    self.unmeasured = unmeasured
    // what was given meanwhile is not in it
    var list = made, late: [Int] = []
    for (photo, g) in self.given {
      if g.serial > since { if list.set(g.marks, of: photo) { late.append(photo) } }
    }
    for (photo, shape) in shapes where shape.serial > since { list.set(aspect: shape.aspect, of: photo) }
    shapes = shapes.filter { $0.value.serial > since }
    if !shapes.isEmpty { self.unmeasured.removeAll { shapes[$0] != nil } }
    listed = source
    sorted = order
    guard change != nil || !late.isEmpty else { return }
    self.list = list
    switch change {
    case .marks(let photos)?: onChange?(.marks(photos + late))
    case let change?: onChange?(change)
    case nil: if !late.isEmpty { onChange?(.marks(late)) }
    }
  }

  /// off the main thread: a list can hold tens of thousands. no change: nil
  private nonisolated static func made(_ reader: Reader, _ source: PhotoSource, _ order: PhotoOrder, after last: PhotoList?,
                                       keepsOrder: Bool, given: [Int: PhotoMarks], hidden: Set<Int>) async -> (PhotoList, Change?, unmeasured: [Int]) {
    var photos = await reader.photos(source, order)
    if !hidden.isEmpty { photos.removeAll { hidden.contains($0.id) } }
    guard let last else {
      var list = PhotoList(photos)
      for (photo, marks) in given { list.set(marks, of: photo) }
      return (list, .source, list.unmeasured)
    }
    var list = PhotoList(keepsOrder ? last.keepingOrder(photos) : photos, after: last)
    list.keepAspects(of: last)
    for (photo, marks) in given { list.set(marks, of: photo) }
    let unmeasured = list.unmeasured
    // compared here: it takes the longer, the longer the list
    guard list.photos.elementsEqual(last.photos, by: { $0.id == $1.id && $0.aspect == $1.aspect }) else { return (list, .photos, unmeasured) }
    let other = zip(list.photos, last.photos).filter { $0.marks != $1.marks }.map(\.0.id)
    if other.isEmpty, list != last { return (list, .marks([]), unmeasured) }
    return (list, other.isEmpty ? nil : .marks(other), unmeasured)
  }

  /// a photo was given marks: they show at once, and once they are written the
  /// library is read again, as the photo may have left the list, or come back
  public func gave(_ marks: PhotoMarks, to photo: Int) { gave([photo: marks]) }

  /// the same of several
  public func gave(_ all: [Int: PhotoMarks]) {
    serial += 1
    var changed: [Int] = []
    var list = list
    for (photo, marks) in all {
      given[photo] = (marks, serial)
      if list.set(marks, of: photo) { changed.append(photo) }
    }
    if !changed.isEmpty {
      self.list = list
      onChange?(.marks(changed))
    }
    waiting?.cancel()
    waiting = Task {
      try? await Task.sleep(for: pause)
      guard !Task.isCancelled else { return }
      let written = serial
      await marksWritten()
      guard !Task.isCancelled else { return }
      given = given.filter { $0.value.serial > written }
      await readPhotos()
      await count()
    }
  }
}
