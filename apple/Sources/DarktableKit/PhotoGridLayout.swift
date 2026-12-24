import CoreGraphics
import Foundation

/// where the grid's photos lie: in rows, read from left to right. of the
/// photo grid each full row is as high as makes its photos, whole and in
/// their own proportions, fill the width; of the square grid all cells are
/// one size. it needs the photos' proportions alone, so that nothing moves as
/// their pictures come. made on a worker for a large library
public struct PhotoGridLayout: Sendable {
  public enum Style: String, CaseIterable, Sendable {
    case photo, square

    public var title: String { self == .photo ? "Photo Grid" : "Square Grid" }
    public var symbol: String { self == .photo ? "rectangle.3.group" : "square.grid.3x3" }
  }
  public struct Metrics: Equatable, Sendable {
    public var style: Style
    public var width: Double
    /// what the slider says: rows come close to it
    public var rowHeight: Double
    /// pixels to a point
    public var scale: Double

    public init(style: Style = .photo, width: Double, rowHeight: Double, scale: Double = 2) {
      (self.style, self.width, self.rowHeight, self.scale) = (style, width, rowHeight, scale)
    }
  }
  struct Row: Equatable, Sendable {
    let first: Int
    let count: Int
    var y: Double
    let height: Double
    /// how far from the slider's height it is before it is rounded to pixels:
    /// the logarithm of their ratio
    var off = 0.0
  }

  public static let heights = 100.0...400.0
  public static let standard = 200.0
  /// between photos, and around them all
  public static let gap = 8.0
  /// of a photo the library cannot tell the proportions of
  public static let unknown = 1.5
  /// a thinner strip could not be seen, nor clicked: the picture is fitted into it
  static let aspects = 0.1...20.0
  /// a row is not stretched past this many times its height, nor lowered past
  /// it, unless its photos leave no other way
  private static let mostOff = 1.5
  /// `set` keeps the rows from so many after the last change on, to be quick
  /// in a large library: nearly always they would come out the same
  private static let reach = 64

  public let metrics: Metrics
  private var aspects: [Double]
  private(set) var rows: [Row] = []

  public var count: Int { aspects.count }
  private var inside: Double { max(metrics.width - 2 * Self.gap, 1) }

  /// `aspects`: each photo's width over its height, nil for not known
  public init(_ aspects: [Double?], _ metrics: Metrics) {
    self.metrics = metrics
    self.aspects = aspects.map(Self.usable)
    build(from: 0, Self.gap)
  }

  /// the same photos at another size
  public func with(_ metrics: Metrics) -> PhotoGridLayout {
    var other = PhotoGridLayout([], metrics)
    other.aspects = aspects
    other.build(from: 0, Self.gap)
    return other
  }

  private static func usable(_ aspect: Double?) -> Double {
    guard let aspect, aspect.isFinite, aspect > 0 else { return unknown }
    return aspect.held(to: aspects)
  }

  public var height: Double { rows.last.map { $0.y + $0.height + Self.gap } ?? 0 }

  // MARK: rows

  private func rounded(_ v: Double) -> Double { (v * metrics.scale).rounded() / metrics.scale }

  /// of the square grid: how many to a row, and how large
  private var squares: (across: Int, side: Double) {
    let across = max(((inside + Self.gap) / (metrics.rowHeight + Self.gap)).rounded(.down), 1)
    return (Int(across), (inside - (across - 1) * Self.gap) / across)
  }

  /// one way to fill the row that begins at some photo
  private struct Choice {
    let count: Int
    let height: Double
    /// as the row's
    let off: Double
    /// of this row and of the best ones after it
    let cost: Double
    /// the row after it, in `choices`
    let next: Int
  }

  /// adds the rows from `place` on, up to where `later` begins if there is
  /// such a row: of all divisions the one whose heights are closest to the
  /// slider's and to their neighbors', by squares. worked out from the end, so
  /// what follows a row depends on that row alone and not on those before it.
  /// false, and none added, if no row can end where `later` begins
  @discardableResult
  private mutating func build(from place: Int, _ y: Double, to later: Row? = nil) -> Bool {
    let end = later?.first ?? count
    let pixel = 1 / metrics.scale
    var place = place, y = y
    func add(_ n: Int, _ height: Double, off: Double = 0) {
      let height = max(rounded(height), pixel)
      rows.append(Row(first: place, count: n, y: y, height: height, off: off))
      place += n
      y += height + Self.gap
    }
    if metrics.style == .square {
      let (across, side) = squares
      while place < end { add(min(across, end - place), side) }
      return true
    }
    guard place < end else { return true }
    let start = place, wanted = metrics.rowHeight
    var choices: [Choice] = []
    // which of them are for the row at a place, counted from `start`
    var those = Array(repeating: 0..<0, count: end - start)
    func best(_ range: Range<Int>, after last: Double) -> (cost: Double, choice: Int) {
      var least = (cost: Double.infinity, choice: range.lowerBound)
      for i in range {
        let step = choices[i].off - last, cost = choices[i].cost + step * step
        // of equal ones always the same, whatever the rounding
        if cost < least.cost - 1e-9 { least = (cost, i) }
      }
      return least
    }
    for first in stride(from: end - 1, through: start, by: -1) {
      let begin = choices.count
      var sum = 0.0
      for next in first + 1...end {
        sum += aspects[next - 1]
        var height = max((inside - Double(next - first - 1) * Self.gap) / sum, pixel)
        // the last row is not stretched
        if next == count { height = min(height, wanted) }
        if height > wanted * Self.mostOff { continue }
        if height < wanted / Self.mostOff, choices.count > begin { break }
        let off = log(height / wanted), step = later.map { $0.off - off } ?? 0
        let rest = next < end ? best(those[next - start], after: off) : (cost: step * step, choice: 0)
        choices.append(Choice(count: next - first, height: height, off: off, cost: off * off + rest.cost, next: rest.choice))
      }
      those[first - start] = begin..<choices.count
    }
    var (cost, at) = best(those[0], after: rows.last?.off ?? 0)
    guard cost.isFinite else { return false }
    while place < end {
      add(choices[at].count, choices[at].height, off: choices[at].off)
      at = choices[at].next
    }
    return true
  }

  /// some photos have other proportions. the rows before the first of them
  /// stay, and its row begins where it did: a new layout may divide some before
  /// it otherwise, which would move what is in sight. those well after them
  /// only move up or down, if the photos between can be divided to meet them
  public mutating func set(_ changes: [Int: Double?]) {
    let changes = changes.mapValues(Self.usable).filter { aspects.indices.contains($0.key) && aspects[$0.key] != $0.value }
    guard let first = changes.keys.min(), let last = changes.keys.max() else { return }
    for (place, aspect) in changes { aspects[place] = aspect }
    guard metrics.style == .photo else { return }
    let from = row(of: first), to = row(of: last) + Self.reach, start = rows[from]
    let later = Array(rows.dropFirst(to))
    rows.removeSubrange(from...)
    guard let next = later.first, build(from: start.first, start.y, to: next) else {
      build(from: start.first, start.y)
      return
    }
    let down = height - next.y
    rows += later.map { row in
      var row = row
      row.y += down
      return row
    }
  }

  // MARK: photos

  /// the last row for which `isBefore`, of those that begin with some
  private func lastRow(_ isBefore: (Row) -> Bool) -> Int {
    var low = 0, high = rows.count
    while low < high {
      let middle = (low + high) / 2
      if isBefore(rows[middle]) { low = middle + 1 } else { high = middle }
    }
    return max(low - 1, 0)
  }

  func row(of place: Int) -> Int { lastRow { $0.first <= place } }

  /// each photo's edges along a row, on whole pixels: a full row ends at the
  /// width's edge
  private func edges(of row: Row) -> [(left: Double, right: Double)] {
    if metrics.style == .square {
      let side = squares.side
      return (0..<row.count).map { n in
        let x = Self.gap + Double(n) * (side + Self.gap)
        return (rounded(x), rounded(x + side))
      }
    }
    let photos = aspects[row.first..<row.first + row.count], sum = photos.reduce(0, +)
    let room = inside - Double(row.count - 1) * Self.gap
    // its height was rounded to pixels: the widths are the whole of the room
    let isFull = row.first + row.count < count || room / sum <= metrics.rowHeight
    let height = isFull ? room / sum : row.height
    var x = Self.gap
    return photos.map { aspect in
      defer { x += aspect * height + Self.gap }
      return (rounded(x), rounded(x + aspect * height))
    }
  }

  public func frame(of place: Int) -> CGRect {
    guard (0..<count).contains(place) else { return .zero }
    let row = rows[row(of: place)], edge = edges(of: row)[place - row.first]
    return CGRect(x: edge.left, y: row.y, width: edge.right - edge.left, height: row.height)
  }

  /// the photos of the rows that reach into this part of the height
  public func places(from top: Double, to bottom: Double) -> Range<Int> {
    guard !rows.isEmpty, bottom > top else { return 0..<0 }
    var first = lastRow { $0.y <= top }
    if rows[first].y + rows[first].height <= top { first += 1 }
    let last = lastRow { $0.y < bottom }
    guard first <= last, first < rows.count, rows[last].y < bottom else { return 0..<0 }
    return rows[first].first..<rows[last].first + rows[last].count
  }

  /// of those rows' photos, with where they are: one row's edges are worked
  /// out once
  public func frames(from top: Double, to bottom: Double) -> [(place: Int, frame: CGRect)] {
    let places = places(from: top, to: bottom)
    guard !places.isEmpty else { return [] }
    return rows[row(of: places.lowerBound)...row(of: places.upperBound - 1)].flatMap { row in
      edges(of: row).enumerated().map { n, edge in
        (row.first + n, CGRect(x: edge.left, y: row.y, width: edge.right - edge.left, height: row.height))
      }
    }
  }

  /// those that touch a rectangle
  public func places(in rect: CGRect) -> [Int] {
    frames(from: rect.minY, to: max(rect.maxY, rect.minY + 0.01)).filter {
      $0.frame.minX < rect.maxX && $0.frame.maxX > rect.minX || $0.frame.minX < rect.minX && $0.frame.maxX > rect.maxX
    }.map(\.place)
  }

  public func place(at point: CGPoint) -> Int? {
    frames(from: point.y, to: point.y + 0.01).first { $0.frame.contains(point) }?.place
  }

  /// the photo nearest to `x` so many rows down, or up; nil past the ends
  public func place(from place: Int, rows by: Int, x: Double? = nil) -> Int? {
    guard (0..<count).contains(place) else { return nil }
    let to = row(of: place) + by, x = x ?? frame(of: place).midX
    guard rows.indices.contains(to) else { return nil }
    func away(_ e: (left: Double, right: Double)) -> Double { max(e.left - x, x - e.right, 0) }
    let near = edges(of: rows[to]).enumerated().min { (away($0.element), abs($0.element.left + $0.element.right - 2 * x))
      < (away($1.element), abs($1.element.left + $1.element.right - 2 * x)) }
    return near.map { rows[to].first + $0.offset }
  }

  /// where to scroll to for a photo to be in sight whole: nowhere if it is,
  /// just far enough if it is close, or else with it in the middle
  public func offset(showing place: Int, from top: Double, visible: Double) -> Double {
    let frame = frame(of: place), most = max(height - visible, 0)
    let first = frame.minY - Self.gap, last = frame.maxY + Self.gap - visible
    let to = top > first ? first : top < last ? last : top
    let isFar = abs(to - top) > visible / 2 || frame.height + 2 * Self.gap > visible
    return min(max(isFar ? frame.midY - visible / 2 : to, 0), most)
  }
}
