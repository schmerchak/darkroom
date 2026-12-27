/// the photos a source has, in order, as the filmstrip shows them and the
/// arrow keys step through them
public struct PhotoList: Equatable, Sendable {
  public private(set) var photos: [LibraryPhoto]
  private let places: [Int: Int]
  /// the photos that left the list, as one unflagged leaves Picked: how many
  /// of the list's come before where each was. steps go on from there, as it
  /// is still in the window, or undo went back to it
  private var gaps: [Int: Int] = [:]

  public init(_ photos: [LibraryPhoto] = []) {
    self.photos = photos
    places = Dictionary(photos.enumerated().map { ($1.id, $0) }) { first, _ in first }
  }

  /// the same source, read again
  init(_ photos: [LibraryPhoto], after last: PhotoList) {
    self.init(photos)
    let gone = Dictionary(grouping: last.gaps.keys.filter { places[$0] == nil }) { last.gaps[$0]! }
    var before = 0
    for at in 0...last.photos.count {
      for photo in gone[at] ?? [] { gaps[photo] = before }
      guard at < last.photos.count else { break }
      let photo = last.photos[at].id
      if let place = places[photo] { before = place + 1 } else { gaps[photo] = before }
    }
  }

  /// photos sorted by what the user just changed, their stars, in the order
  /// they have: one would jump away under the hand. those that are new come
  /// after the photo they are sorted after
  func keepingOrder(_ sorted: [LibraryPhoto]) -> [LibraryPhoto] {
    let now = Dictionary(sorted.map { ($0.id, $0) }) { a, _ in a }
    var after: [Int?: [LibraryPhoto]] = [:], last: Int?
    for photo in sorted {
      if places[photo.id] == nil { after[last, default: []].append(photo) } else { last = photo.id }
    }
    return (after[nil] ?? []) + photos.flatMap { photo in now[photo.id].map { [$0] + (after[photo.id] ?? []) } ?? [] }
  }

  public func place(of photo: Int) -> Int? { places[photo] }
  /// as they are listed, and then those that are not
  public func inOrder(_ some: Set<Int>) -> [Int] {
    some.sorted { (places[$0] ?? .max, $0) < (places[$1] ?? .max, $1) }
  }
  /// it is in the list, or was before it left
  func knew(_ photo: Int) -> Bool { places[photo] != nil || gaps[photo] != nil }

  /// the photo that many places on from another; nil past the list's ends.
  /// from none, or one that was never in the list, the first, or going back
  /// the last, as the Finder does with nothing selected
  public func photo(from photo: Int?, by step: Int) -> LibraryPhoto? {
    let to: Int
    if let photo, let place = places[photo] {
      to = place + step
    } else if let photo, let place = gaps[photo] {
      to = step > 0 ? place + step - 1 : place + step
    } else {
      to = step > 0 ? step - 1 : photos.count + step
    }
    return photos.indices.contains(to) ? photos[to] : nil
  }

  /// where to go on as `gone` leave the list, one photo with them: the next that
  /// stays, or else the one before
  public func photo(after photo: Int, without gone: Set<Int>) -> LibraryPhoto? {
    for step in [1, -1] {
      var by = step
      while let next = self.photo(from: photo, by: by) {
        if !gone.contains(next.id) { return next }
        by += step
      }
    }
    return nil
  }

  /// false if it has them, or is not in the list
  @discardableResult mutating func set(_ marks: PhotoMarks, of photo: Int) -> Bool {
    guard let place = places[photo], photos[place].marks != marks else { return false }
    photos[place].marks = marks
    return true
  }

  /// whether set(aspect:of:) would change anything
  func lacks(aspect: Double, of photo: Int) -> Bool {
    guard let place = places[photo] else { return false }
    return !photos[place].isMeasured || photos[place].aspect != aspect
  }

  /// a photo's proportions are known now
  @discardableResult mutating func set(aspect: Double, of photo: Int) -> Bool {
    guard let place = places[photo] else { return false }
    photos[place].isMeasured = true
    guard photos[place].aspect != aspect else { return false }
    photos[place].aspect = aspect
    return true
  }

  /// of photos whose edit may crop them, the proportions they had in another
  /// list until they are measured: they would jump there and back
  mutating func keepAspects(of last: PhotoList) {
    for i in photos.indices where !photos[i].isMeasured {
      if let place = last.places[photos[i].id], let aspect = last.photos[place].aspect { photos[i].aspect = aspect }
    }
  }

  /// photos were added to the library: the same ones, by their ids there
  func with(_ admitted: [Int: PhotoAdmission.Admitted]) -> PhotoList {
    PhotoList(photos.map { photo in
      guard let now = admitted[photo.id] else { return photo }
      return LibraryPhoto(id: now.photo, folder: now.folder, name: photo.name, version: photo.version, marks: now.marks, isEdited: photo.isEdited,
                          captured: photo.captured, added: photo.added, aspect: photo.aspect)
    }, after: self)
  }

  public var unmeasured: [Int] { photos.filter { !$0.isMeasured }.map(\.id) }
}
