import CoreGraphics
import Foundation
import Testing
@testable import DarktableKit

struct PhotoGridLayoutTests {
  static let gap = PhotoGridLayout.gap
  func layout(_ aspects: [Double?], width: Double = 1000, _ height: Double = 200, _ style: PhotoGridLayout.Style = .photo, scale: Double = 2) -> PhotoGridLayout {
    PhotoGridLayout(aspects, .init(style: style, width: width, rowHeight: height, scale: scale))
  }
  /// the shapes a library has, always the same ones
  static func mixed(_ count: Int, seed: UInt64 = 7) -> [Double?] {
    var state = seed
    return (0..<count).map { _ in
      state = state &* 6364136223846793005 &+ 1442695040888963407
      return [1.5, 1.5, 1.5, 0.667, 0.667, 1.0, 1.333, 0.75, 1.778, 0.5625, 3.0, nil, 12, 0.2][Int(state >> 33) % 14]
    }
  }
  static let widths = [460.0, 700, 1000.5, 1720, 2560]

  @Test(arguments: widths, [100.0, 200, 400]) func fullRowsFillTheWidthAndNothingOverlaps(width: Double, height: Double) {
    let l = layout(Self.mixed(500), width: width, height)
    var y = Self.gap, next = 0
    for (i, row) in l.rows.enumerated() {
      #expect(row.first == next && row.y == y && row.count > 0)
      let frames = (row.first..<row.first + row.count).map(l.frame)
      #expect(frames[0].minX == CGFloat(Self.gap))
      for (a, b) in zip(frames, frames.dropFirst()) { #expect(abs(b.minX - a.maxX - Self.gap) <= 0.5) }
      let isLast = i == l.rows.count - 1
      if isLast {
        #expect(frames.last!.maxX <= width - Self.gap + 0.5 && row.height <= height)
      } else {
        #expect(abs(frames.last!.maxX - (width - Self.gap)) <= 0.25)
        #expect(row.height <= height * 1.5 + 0.5)
      }
      next += row.count
      y += row.height + Self.gap
    }
    #expect(next == 500 && l.height == y)
  }

  @Test func aCellHasItsPhotosProportions() {
    let aspects = Self.mixed(300), l = layout(aspects)
    for (i, aspect) in aspects.enumerated() {
      let f = l.frame(of: i)
      // a pixel of rounding on either side
      #expect(abs(f.width - (aspect ?? 1.5) * f.height) <= 0.51 + 0.26 * (aspect ?? 1.5), "\(i): \(f)")
    }
  }

  @Test func framesLieOnWholePixels() {
    for scale in [1.0, 2] {
      let l = layout(Self.mixed(100), width: 933, 170, scale: scale)
      for i in 0..<100 {
        let f = l.frame(of: i)
        for v in [f.minX, f.maxX, f.minY, f.maxY] { #expect((v * scale).rounded() == v * scale) }
      }
    }
  }

  @Test func rowsComeCloseToTheHeightAskedFor() {
    let l = layout(Array(repeating: 1.5, count: 400), width: 1600, 200)
    #expect(l.rows.dropLast().allSatisfy { abs($0.height - 200) < 30 })
    // all alike, all rows are
    #expect(Set(l.rows.dropLast().map(\.count)).count == 1)
  }

  @Test func onePhotoIsNotStretched() {
    let l = layout([1.5])
    #expect(l.frame(of: 0) == CGRect(x: 8, y: 8, width: 300, height: 200) && l.height == 216)
  }

  @Test func onePhotoWiderThanTheRowIsLimitedToIt() {
    #expect(layout([10]).frame(of: 0) == CGRect(x: 8, y: 8, width: 984, height: 98.5))
    // in the middle too
    let l = layout([1.5, 1.5, 1.5, 30, 1.5, 1.5, 1.5])
    #expect((0..<7).allSatisfy { l.frame(of: $0).maxX <= 992.25 && l.frame(of: $0).height >= 20 })
  }

  @Test func noPhotosAndNoRoom() {
    #expect(layout([]).height == 0 && layout([]).places(from: 0, to: 100).isEmpty && layout([]).place(at: .zero) == nil)
    let none = layout([1.5, 0.7], width: 0)
    #expect(none.rows.count == 2 && none.height.isFinite)
  }

  @Test func shapesThatMakeNoSense() {
    let l = layout([.nan, .infinity, 0, -3, nil, 1e9, 1e-9])
    for i in 0..<5 { #expect(abs(l.frame(of: i).width / l.frame(of: i).height - 1.5) < 0.02) }
    #expect((0..<7).allSatisfy { l.frame(of: $0).width > 0 && l.frame(of: $0).height > 0 })
  }

  @Test(arguments: PhotoGridLayout.Style.allCases) func whatIsInSight(style: PhotoGridLayout.Style) {
    let l = layout(Self.mixed(400), width: 900, 150, style)
    for top in stride(from: -100.0, through: l.height + 50, by: 61) {
      let seen = (0..<400).filter { l.frame(of: $0).minY < top + 300 && l.frame(of: $0).maxY > top }
      #expect(Array(l.places(from: top, to: top + 300)) == seen)
      let frames = l.frames(from: top, to: top + 300)
      #expect(frames.map(\.place) == seen && frames.allSatisfy { $0.frame == l.frame(of: $0.place) })
    }
  }

  @Test func whatAPointAndARectangleTouch() {
    let l = layout(Self.mixed(200))
    for i in 0..<200 {
      let f = l.frame(of: i)
      #expect(l.place(at: CGPoint(x: f.midX, y: f.midY)) == i)
      #expect(l.places(in: f.insetBy(dx: f.width / 3, dy: f.height / 3)) == [i])
    }
    #expect(l.place(at: CGPoint(x: 4, y: 4)) == nil)
    let box = CGRect(x: 200, y: 150, width: 400, height: 500)
    #expect(l.places(in: box) == (0..<200).filter { l.frame(of: $0).intersects(box) })
    // no wider than a line, as a drag straight down
    let line = CGRect(x: 300, y: 0, width: 0, height: 900)
    #expect(l.places(in: line) == (0..<200).filter { l.frame(of: $0).minX < 300 && l.frame(of: $0).maxX > 300 && l.frame(of: $0).minY < 900 })
  }

  @Test func upAndDownGoToTheNearest() {
    let l = layout(Self.mixed(200))
    for i in 0..<200 {
      let row = l.row(of: i)
      for by in [-1, 1] {
        let to = l.place(from: i, rows: by)
        guard l.rows.indices.contains(row + by) else { #expect(to == nil); continue }
        #expect(l.row(of: to!) == row + by)
        let x = l.frame(of: i).midX
        func away(_ p: Int) -> Double { max(l.frame(of: p).minX - x, x - l.frame(of: p).maxX, 0) }
        let others = l.rows[row + by]
        #expect(away(to!) == (others.first..<others.first + others.count).map(away).min())
      }
    }
    // a column kept past a wide photo
    let kept = layout([1, 1, 1, 1, 1, 9.5, 1, 1, 1, 1, 1, 1])
    let wide = kept.place(from: 4, rows: 1)!
    #expect(wide == 5 && kept.place(from: 5, rows: 1, x: kept.frame(of: 4).midX)! >= 9)
  }

  // as a crop: the rows before it, and those further on, are only moved
  @Test func anotherShapeChangesNoMoreThanItHasTo() {
    let aspects = Self.mixed(2000), before = layout(aspects)
    for (n, place) in [0, 1, 500, 501, 502, 503, 1200, 1998, 1999].enumerated() {
      let to = [3, 0.5, 1, nil, 12][n % 5]
      var changed = before
      changed.set([place: to])
      var all = aspects
      all[place] = to
      let row = before.row(of: place)
      #expect(changed.rows.prefix(row) == before.rows.prefix(row) && changed.rows[row].first == before.rows[row].first)
      expectWhole(changed, all)
      let same = zip(before.rows.reversed(), changed.rows.reversed()).prefix { $0.first == $1.first && $0.count == $1.count && $0.height == $1.height }
      #expect(same.count >= before.rows.count - row - 64, "\(place)")
      // taken back all is as it was, unless the photo went to the next row:
      // that one still begins where it did then
      let stayed = changed.row(of: place) == row
      changed.set([place: aspects[place]])
      #expect(changed.rows == before.rows || !stayed, "\(place), and back")
      expectWhole(changed, aspects)
    }
    var many = before, all = aspects
    let changes: [Int: Double?] = [3: 1, 700: 0.5, 701: 2, 1500: 4, 5000: 1, -1: 1]
    many.set(changes)
    for (p, a) in changes where all.indices.contains(p) { all[p] = a }
    expectWhole(many, all)
    let once = many.rows
    many.set([:])
    #expect(many.rows == once)
  }

  // not the same as a new layout: that may divide rows before the photo
  // otherwise too. from the photo's row on both are as even
  @Test func aNewLayoutMayDivideTheRowsBeforeAnotherShapeOtherwise() {
    let aspects = Self.library(600, seed: 1), before = layout(aspects, width: 1400)
    var others = 0
    for place in stride(from: 100, to: 500, by: 7) {
      var changed = before, all = aspects
      all[place] = 2.5
      changed.set([place: 2.5])
      let new = layout(all, width: 1400)
      let row = before.row(of: place)
      if new.rows.prefix(row) != before.rows.prefix(row) { others += 1 }
      #expect(Self.unevenness(changed.rows.map(\.height), 200) < Self.unevenness(new.rows.map(\.height), 200) + 0.3, "\(place)")
    }
    #expect(others > 0)
  }

  // pairs only: they never meet the old rows again
  @Test func rowsThatCannotMeetTheOldOnes() {
    let aspects = Array(repeating: Double?(1.5), count: 1001)
    var l = layout(aspects, width: 560, 180)
    #expect(l.rows.dropLast().allSatisfy { $0.count == 2 })
    l.set([0: 20])
    #expect(l.rows[0].count == 1 && l.rows.dropFirst().allSatisfy { $0.count == 2 })
    expectWhole(l, [20] + aspects.dropFirst())
  }

  func expectWhole(_ l: PhotoGridLayout, _ aspects: [Double?]) {
    var next = 0, y = Self.gap
    for row in l.rows {
      #expect(row.first == next && row.y == y)
      let photos = (row.first..<row.first + row.count).map(l.frame)
      #expect(row.first + row.count == aspects.count || abs(photos.last!.maxX - (l.metrics.width - Self.gap)) <= 0.25)
      for (n, f) in photos.enumerated() {
        let aspect = aspects[row.first + n] ?? 1.5
        #expect(abs(f.width - aspect * f.height) <= 0.51 + 0.26 * aspect)
      }
      next += row.count
      y += row.height + Self.gap
    }
    #expect(next == aspects.count && l.height == y)
  }

  /// photos as they are taken: a few of one shape after another
  static func library(_ count: Int, seed: UInt64) -> [Double?] {
    var state = seed &* 7919 &+ 13
    func next(_ n: Int) -> Int {
      state = state &* 6364136223846793005 &+ 1442695040888963407
      return Int(state >> 33) % n
    }
    var all: [Double?] = []
    while all.count < count {
      let k = next(100), shape = k < 55 ? 1.5 : k < 80 ? 2.0 / 3 : k < 88 ? 4.0 / 3 : k < 91 ? 0.75 : k < 97 ? 16.0 / 9 : 3
      all += Array(repeating: shape, count: shape == 3 ? 1 : 1 + next(8))
    }
    return Array(all.prefix(count))
  }
  /// what the rows are divided by, the last one aside
  static func unevenness(_ heights: [Double], _ wanted: Double) -> Double {
    let off = heights.dropLast().map { log($0 / wanted) }
    return zip(off, [0] + off).reduce(0) { $0 + $1.0 * $1.0 + ($1.0 - $1.1) * ($1.0 - $1.1) }
  }
  /// each row ended by itself where it is closer to the height asked for, as
  /// it was at first
  static func rowByRow(_ aspects: [Double?], _ width: Double, _ wanted: Double) -> [Double] {
    var heights: [Double] = [], sum = 0.0, n = 0.0, last = Double.infinity
    for aspect in aspects.map({ $0 ?? 1.5 }) {
      func height() -> Double { (width - 2 * gap - (n - 1) * gap) / sum }
      sum += aspect
      n += 1
      if height() <= wanted {
        if n > 1, last <= wanted * 1.5, last / wanted < wanted / height() {
          heights.append(last)
          (sum, n) = (aspect, 1)
          if height() <= wanted { heights.append(height()); (sum, n, last) = (0, 0, .infinity) } else { last = height() }
        } else {
          heights.append(height())
          (sum, n, last) = (0, 0, .infinity)
        }
      } else { last = height() }
    }
    return heights + [wanted]
  }

  @Test func rowsAreMoreEvenThanOneByOne() {
    var steps = (0, 0), far = (0.0, 0.0), rows = (0, 0), worst = (1.0, 1.0)
    for seed in 1...6 as ClosedRange<UInt64> {
      let aspects = Self.library(500, seed: seed)
      for width in stride(from: 600.0, through: 2400, by: 300) {
        for wanted in [100.0, 200, 300, 400] {
          func judge(_ heights: [Double]) -> (Int, Double, Int, Double) {
            let h = heights.dropLast(), ratios = zip(h, h.dropFirst()).map { max($0 / $1, $1 / $0) }
            return (ratios.filter { $0 > 1.3 }.count, h.reduce(0) { $0 + pow(log($1 / wanted), 2) }, h.count, ratios.max()!)
          }
          let old = Self.rowByRow(aspects, width, wanted), new = layout(aspects, width: width, wanted).rows.map(\.height)
          #expect(Self.unevenness(new, wanted) < Self.unevenness(old, wanted) + 0.1, "\(seed) \(width) \(wanted)")
          let o = judge(old), n = judge(new)
          steps = (steps.0 + o.0, steps.1 + n.0)
          far = (far.0 + o.1, far.1 + n.1)
          rows = (rows.0 + o.2, rows.1 + n.2)
          worst = (max(worst.0, o.3), max(worst.1, n.3))
        }
      }
    }
    // neighbors that differ much, and the distance from the slider's height
    #expect(Double(steps.1) / Double(rows.1) < 0.7 * Double(steps.0) / Double(rows.0), "\(steps) \(rows)")
    #expect(sqrt(far.1 / Double(rows.1)) < 1.03 * sqrt(far.0 / Double(rows.0)), "\(far)")
    #expect(worst.1 < worst.0)
  }

  // as the window's edge is dragged: what is around a photo stays as it is
  // over most steps
  @Test func aLittleWiderDividesFewRowsOtherwise() {
    let aspects = Self.library(400, seed: 2)
    var others = 0, steps = 0, last = layout(aspects, width: 1200)
    for width in stride(from: 1202.0, through: 1500, by: 2) {
      let l = layout(aspects, width: width)
      for place in stride(from: 20, to: 380, by: 40) {
        func around(_ l: PhotoGridLayout) -> [Int] { (-1...2).map { l.rows[l.row(of: place) + $0].first } }
        steps += 1
        if around(l) != around(last) { others += 1 }
      }
      last = l
    }
    #expect(Double(others) / Double(steps) < 0.08, "\(others) of \(steps)")
  }

  @Test func squares() {
    let l = layout(Self.mixed(52), width: 1000, 180, .square)
    let sizes = (0..<52).map { l.frame(of: $0) }
    #expect(sizes.allSatisfy { abs($0.width - $0.height) <= 0.5 && abs($0.width - sizes[0].width) <= 0.5 && $0.width >= 180 })
    // the last row's lie under the others
    #expect(l.rows.last!.count == 52 % l.rows[0].count && l.frame(of: 51).minX == l.frame(of: 51 % l.rows[0].count).minX)
    #expect(l.frame(of: l.rows[0].count - 1).maxX == 992)
    var same = l
    same.set([4: 9])
    #expect(same.rows == l.rows)
    #expect(layout([1, 1], width: 100, 400, .square).rows.map(\.count) == [1, 1])
  }

  @Test func scrolledNoFurtherThanNeeded() {
    let l = layout(Array(repeating: 1.5, count: 200))
    let place = l.rows[5].first, f = l.frame(of: place)
    let top = Double(f.minY), bottom = Double(f.maxY), middle = Double(f.midY)
    #expect(l.offset(showing: place, from: top - 100, visible: 600) == top - 100)
    #expect(l.offset(showing: place, from: top + 10, visible: 600) == top - 8)
    #expect(l.offset(showing: place, from: bottom - 620, visible: 600) == bottom + 8 - 600)
    #expect(l.offset(showing: place, from: 5000, visible: 600) == middle - 300)
    #expect(l.offset(showing: 0, from: 900, visible: 600) == 0)
    #expect(l.offset(showing: 199, from: 0, visible: 600) == l.height - 600)
  }

  @Test func tensOfThousands() {
    let aspects = Self.mixed(50_000), l = layout(aspects, width: 1700)
    #expect(l.rows.last!.first + l.rows.last!.count == 50_000)
    let other = l.with(.init(width: 900, rowHeight: 120))
    #expect(other.rows == layout(aspects, width: 900, 120).rows)
    let middle = other.places(from: other.height / 2, to: other.height / 2 + 800)
    #expect(middle.count < 200 && middle.contains(other.place(from: middle.lowerBound, rows: 1)!))
  }
}
