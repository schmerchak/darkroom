/// the photos selected in the grid and the filmstrip, by their ids: the list
/// can change around them. one of them is the current one, whose marks the bar
/// shows and which the arrow keys go on from. while a photo is in the window it
/// is that one, and always selected
public struct PhotoSelection: Equatable, Sendable {
  public private(set) var photos: Set<Int> = []
  public private(set) var current: Int?
  /// where a range begins that Shift extends
  private var anchor: Int?
  /// where it ends: at the current one, but after a click that left that as it was
  private var end: Int?
  /// what was selected beside that range
  private var beside: Set<Int> = []

  public init() {}

  public var isEmpty: Bool { photos.isEmpty }

  public mutating func select(_ photo: Int?) {
    photos = photo.map { [$0] } ?? []
    goOn(from: photo, beside: [])
  }

  private mutating func goOn(from photo: Int?, beside: Set<Int>) {
    (current, anchor, end) = (photo, photo, photo)
    self.beside = beside
  }

  /// several at once, as undo of a mark given to them does
  public mutating func select(_ these: [Int]) {
    select(these.first)
    photos = Set(these)
  }

  /// it was opened: on the way back it is the current one, of several if it
  /// was among them
  public mutating func makeCurrent(_ photo: Int) {
    if photos.contains(photo) { goOn(from: photo, beside: photos.subtracting([photo])) } else { select(photo) }
  }

  /// a photo in the window that is not in the list stays selected
  public mutating func selectAll(of list: PhotoList) {
    guard let first = list.photos.first?.id else { return }
    photos.formUnion(list.photos.map(\.id))
    // a key that extends it leaves none of them out
    goOn(from: current ?? first, beside: photos)
  }

  /// Command and a click: in, or out again. `keepingCurrent`: in the filmstrip,
  /// where the photo in the window stays unless it is the one taken out, and
  /// one is always left
  public mutating func toggle(_ photo: Int, in list: PhotoList, keepingCurrent: Bool = false) {
    if photos.insert(photo).inserted {
      let next = keepingCurrent ? current ?? photo : photo
      return goOn(from: next, beside: photos.subtracting([next]))
    }
    guard !keepingCurrent || photos.count > 1 else { return }
    photos.remove(photo)
    goOn(from: current == photo ? nearest(to: list.place(of: photo), in: list) : current, beside: photos)
  }

  /// Shift and a click, or an arrow key: from where the range began to this
  /// one, in the list's order. `keepingCurrent` as in toggle
  public mutating func extend(to photo: Int, in list: PhotoList, keepingCurrent: Bool = false) {
    guard let to = list.place(of: photo) else { return }
    // the range goes on from the current one: a new one, if it was not there.
    // it takes nothing out then
    if (keepingCurrent ? anchor : end) != current { goOn(from: current, beside: photos) }
    guard let anchor, let from = list.place(of: anchor) else { return select(photo) }
    photos = beside.union(list.photos[min(from, to)...max(from, to)].map(\.id))
    end = photo
    if !keepingCurrent { current = photo }
  }

  /// a rectangle drawn over these; with Command or Shift beside what was
  /// selected as it was begun, `start`
  public mutating func box(_ these: [Int], adding start: PhotoSelection?) {
    let all = (start?.photos ?? []).union(these)
    guard all != photos || start == nil else { return }
    let kept = [start?.current, current].compactMap(\.self).first(where: all.contains)
    select(kept ?? these.first)
    photos = all
    beside = all
  }

  /// photos were added to the library: they are selected by their ids there
  public mutating func follow(_ admitted: [Int: PhotoAdmission.Admitted]) {
    func now(_ photo: Int) -> Int { admitted[photo]?.photo ?? photo }
    (photos, beside) = (Set(photos.map(now)), Set(beside.map(now)))
    (current, anchor, end) = (current.map(now), anchor.map(now), end.map(now))
  }

  /// the list is another: what left it is no longer selected. if that is all
  /// of them, the photo next to the current one is. `open`: the one in the
  /// window, which stays there
  public mutating func follow(_ list: PhotoList, keeping open: Int? = nil) {
    guard !photos.isEmpty else { return }
    let staying = photos.filter { $0 == open || list.place(of: $0) != nil }
    guard staying.count < photos.count else { return }
    guard !staying.isEmpty else {
      // one that never was in it, of a file opened, has none
      let next = current.flatMap { list.knew($0) ? list.photo(from: $0, by: 1) ?? list.photo(from: $0, by: -1) : nil }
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
    if end.map(staying.contains) != true { end = current }
  }

  private func nearest(to place: Int?, in list: PhotoList) -> Int? {
    let places = photos.compactMap { id in list.place(of: id).map { (id: id, place: $0) } }
    let place = place ?? 0
    return places.min { (abs($0.place - place), $0.place) < (abs($1.place - place), $1.place) }?.id
  }
}
