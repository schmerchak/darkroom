/// the photos selected in the grid, by their ids: the list can change around
/// them. one of them is the current one, whose marks the bar shows and which
/// the arrow keys go on from
public struct GridSelection: Equatable, Sendable {
  public private(set) var photos: Set<Int> = []
  public private(set) var current: Int?
  /// where a range begins that Shift extends
  private var anchor: Int?
  /// what was selected beside that range
  private var beside: Set<Int> = []

  public init() {}

  public var isEmpty: Bool { photos.isEmpty }

  public mutating func select(_ photo: Int?) {
    photos = photo.map { [$0] } ?? []
    (current, anchor, beside) = (photo, photo, [])
  }

  /// several at once, as undo of a mark given to them does
  public mutating func select(_ these: [Int]) {
    select(these.first)
    photos = Set(these)
  }

  /// it was opened: on the way back it is the current one, of several if it
  /// was among them
  public mutating func makeCurrent(_ photo: Int) {
    if photos.contains(photo) { (current, anchor) = (photo, photo) } else { select(photo) }
  }

  public mutating func selectAll(of list: PhotoList) {
    guard let first = list.photos.first?.id else { return }
    if current == nil { select(first) }
    photos = Set(list.photos.map(\.id))
    beside = []
  }

  /// Command and a click: in, or out again
  public mutating func toggle(_ photo: Int, in list: PhotoList) {
    if photos.insert(photo).inserted {
      (current, anchor) = (photo, photo)
      beside = photos.subtracting([photo])
      return
    }
    photos.remove(photo)
    if current == photo { current = nearest(to: list.place(of: photo), in: list) }
    anchor = current
    beside = photos
  }

  /// Shift and a click, or an arrow key: from where the range began to this
  /// one, in the list's order
  public mutating func extend(to photo: Int, in list: PhotoList) {
    guard let to = list.place(of: photo) else { return }
    guard let anchor, let from = list.place(of: anchor) else { return select(photo) }
    photos = beside.union(list.photos[min(from, to)...max(from, to)].map(\.id))
    current = photo
  }

  /// a rectangle drawn over these; with Command or Shift beside what was
  /// selected as it was begun, `start`
  public mutating func box(_ these: [Int], adding start: GridSelection?) {
    let all = (start?.photos ?? []).union(these)
    guard all != photos || start == nil else { return }
    let kept = [start?.current, current].compactMap(\.self).first(where: all.contains)
    select(kept ?? these.first)
    photos = all
    beside = all
  }

  /// the list is another: what left it is no longer selected. if that is all
  /// of them, the photo next to the current one is
  public mutating func follow(_ list: PhotoList) {
    guard !photos.isEmpty else { return }
    let staying = photos.filter { list.place(of: $0) != nil }
    guard staying.count < photos.count else { return }
    guard !staying.isEmpty else {
      let next = current.flatMap { list.photo(from: $0, by: 1) ?? list.photo(from: $0, by: -1) }
      return select(next?.id)
    }
    let last = current
    photos = staying
    beside.formIntersection(staying)
    if let last, !staying.contains(last) {
      let next = list.photo(from: last, by: 1).flatMap { list.place(of: $0.id) }
      current = nearest(to: next, in: list)
    }
    if anchor.map(staying.contains) != true { anchor = current }
  }

  private func nearest(to place: Int?, in list: PhotoList) -> Int? {
    let places = photos.compactMap { id in list.place(of: id).map { (id: id, place: $0) } }
    let place = place ?? 0
    return places.min { (abs($0.place - place), $0.place) < (abs($1.place - place), $1.place) }?.id
  }
}
