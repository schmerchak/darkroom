/// the photos a source has, in order, as the filmstrip shows them and the
/// arrow keys step through them
public struct PhotoList: Equatable, Sendable {
  public private(set) var photos: [LibraryPhoto]
  private let places: [Int: Int]
  /// the photo in the window left the list, as one unflagged leaves Picked:
  /// how many of the list's photos come before where it was. steps go on
  /// from there
  private var gap: Gap?

  private struct Gap: Equatable {
    let photo: Int
    let place: Int
  }

  public init(_ photos: [LibraryPhoto] = []) {
    self.photos = photos
    places = Dictionary(photos.enumerated().map { ($1.id, $0) }) { first, _ in first }
  }

  /// the same source, read again. `shown` is the photo in the window
  init(_ photos: [LibraryPhoto], after last: PhotoList, shown: Int?) {
    self.init(photos)
    guard let shown, places[shown] == nil, let was = last.places[shown] ?? last.place(ofGap: shown) else { return }
    let before = last.photos[..<was].last { places[$0.id] != nil }.flatMap { places[$0.id] }
    let next = last.photos[was...].first { places[$0.id] != nil }.flatMap { places[$0.id] }
    gap = Gap(photo: shown, place: before.map { $0 + 1 } ?? next ?? 0)
  }

  private func place(ofGap photo: Int) -> Int? { gap?.photo == photo ? gap?.place : nil }

  public func place(of photo: Int) -> Int? { places[photo] }

  /// the photo that many places on from another; nil past the list's ends.
  /// from none, or one that was never in the list, the first, or going back
  /// the last, as the Finder does with nothing selected
  public func photo(from photo: Int?, by step: Int) -> LibraryPhoto? {
    let to: Int
    if let photo, let place = places[photo] {
      to = place + step
    } else if let photo, let place = place(ofGap: photo) {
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
