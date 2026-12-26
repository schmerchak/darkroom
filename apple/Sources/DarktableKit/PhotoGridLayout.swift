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
  }

  public static let heights = 100.0...400.0
  public static let standard = 200.0
  /// between photos, and around them all
  public static let gap = 4.0
  /// of a photo the library cannot tell the proportions of
  public static let unknown = 1.5
  /// a thinner strip could not be seen, nor clicked: the picture is fitted into it
  static let aspects = 0.1...20.0
  /// a row is not stretched past this many times its height for the sake of
  /// a wide photo after it
  private static let mostStretch = 1.5

  public let metrics: Metrics
  private var aspects: [Double]
  private(set) var rows: [Row] = []

  public var count: Int { aspects.count }
  private var inside: Double { max(metrics.width - 2 * Self.gap, 1) }

  /// `aspects`: each photo's width over its height, nil for not known
  public init(_ aspects: [Double?], _ metrics: Metrics) {
    self.metrics = metrics
    self.aspects = aspects.map(Self.usable)
    build()
  }

  /// the same photos at another size
  public func with(_ metrics: Metrics) -> PhotoGridLayout {
    var other = PhotoGridLayout([], metrics)
    other.aspects = aspects
    other.build()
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

  /// how many photos the row beginning at `first` has, and its height
  private func row(at first: Int) -> (count: Int, height: Double) {
    let pixel = 1 / metrics.scale
    if metrics.style == .square {
      let (across, side) = squares
      return (min(across, count - first), max(rounded(side), pixel))
    }
    var sum = 0.0, last = Double.infinity
    for place in first..<count {
      sum += aspects[place]
      let n = place - first + 1, height = (inside - Double(n - 1) * Self.gap) / sum
      if height <= metrics.rowHeight {
        // with this one too low, or without it too high: whichever is closer
        let without = last / metrics.rowHeight, with = metrics.rowHeight / max(height, pixel)
        let leavesIt = n > 1 && without <= Self.mostStretch && without < with
        return leavesIt ? (n - 1, rounded(last)) : (n, max(rounded(height), pixel))
      }
      last = height
    }
    // the last row is not stretched
    return (count - first, rounded(metrics.rowHeight))
  }

  /// the row beginning at `place`, and on to the next
  private mutating func addRow(_ place: inout Int, _ y: inout Double) {
    let (n, height) = row(at: place)
    rows.append(Row(first: place, count: n, y: y, height: height))
    place += n
    y += height + Self.gap
  }

  private mutating func build() {
    var place = 0, y = Self.gap
    rows.reserveCapacity(count / 4 + 1)
    while place < count { addRow(&place, &y) }
  }

  /// some photos have other proportions. rows before them stay, and so do
  /// those after them from where the photos are divided into the same ones:
  /// they only move up or down
  public mutating func set(_ changes: [Int: Double?]) {
    let changes = changes.mapValues(Self.usable).filter { aspects.indices.contains($0.key) && aspects[$0.key] != $0.value }
    guard let first = changes.keys.min(), let last = changes.keys.max() else { return }
    for (place, aspect) in changes { aspects[place] = aspect }
    guard metrics.style == .photo else { return }
    // the row before took its first photo into account
    let from = max(row(of: first) - 1, 0)
    let old = Array(rows[from...])
    rows.removeSubrange(from...)
    var place = old[0].first, y = old[0].y, next = 0
    while place < count {
      while next < old.count, old[next].first < place { next += 1 }
      if place > last, next < old.count, old[next].first == place {
        let down = y - old[next].y
        rows += old[next...].map { Row(first: $0.first, count: $0.count, y: $0.y + down, height: $0.height) }
        return
      }
      addRow(&place, &y)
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

  /// the one there, or beside the gap that is there
  public func place(nearest point: CGPoint) -> Int? {
    guard !rows.isEmpty else { return nil }
    return place(from: rows[lastRow { $0.y <= point.y }].first, rows: 0, x: point.x)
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
