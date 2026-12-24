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

  public func place(of photo: Int) -> Int? { places[photo] }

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

  /// false if it has them, or is not in the list
  @discardableResult mutating func set(_ marks: PhotoMarks, of photo: Int) -> Bool {
    guard let place = places[photo], photos[place].marks != marks else { return false }
    photos[place].marks = marks
    return true
  }
}
