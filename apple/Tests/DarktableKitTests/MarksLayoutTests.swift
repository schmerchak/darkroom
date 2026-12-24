import CoreGraphics
import Testing
@testable import DarktableKit

/// a photo's marks on it as it is drawn, in the strip and in the grid
struct MarksLayoutTests {
  static let all = PhotoMarks(stars: 5, flag: .pick, labels: [.red])

  func placed(_ marks: PhotoMarks, _ aspect: Double?, height: Double) -> (photo: CGRect, marks: MarksLayout) {
    let side = FilmstripLayout(height: height).side
    let photo = MarksLayout.photo(aspect.map { CGSize(width: 1000 * $0, height: 1000) }, in: CGRect(x: 4, y: 4, width: side, height: side))
    return (photo, MarksLayout(marks, on: photo, side: side, within: CGRect(origin: .zero, size: FilmstripLayout(height: height).cell)))
  }

  @Test func thePhotoHasTheWholeHeight() {
    let strip = FilmstripLayout(height: 96)
    #expect(strip.side == 80 && strip.cell == CGSize(width: 88, height: 88))
    let square = CGRect(x: 4, y: 4, width: strip.side, height: strip.side)
    #expect(MarksLayout.photo(nil, in: square) == square)
    #expect(MarksLayout.photo(CGSize(width: 512, height: 256), in: square) == CGRect(x: 4, y: 24, width: 80, height: 40))
    #expect(MarksLayout.photo(CGSize(width: 256, height: 512), in: square) == CGRect(x: 24, y: 4, width: 40, height: 80))
  }

  @Test(arguments: [nil, 1.5, 1, 2.0 / 3] as [Double?]) func eachInItsCorner(aspect: Double?) throws {
    let (photo, marks) = placed(Self.all, aspect, height: 96)
    let label = try #require(marks.label), flag = try #require(marks.flag), stars = try #require(marks.stars)
    #expect(!marks.isCompact)
    #expect(abs(label.minX - photo.minX - 4) <= 0.5 && abs(label.minY - photo.minY - 4) <= 0.5)
    #expect(abs(photo.maxX - flag.maxX - 4) <= 0.5 && flag.minY == label.minY)
    #expect(abs(stars.midX - photo.midX) <= 0.5 && abs(photo.maxY - stars.maxY - 4) <= 0.5)
  }

  @Test func theyGrowWithTheStrip() {
    let sizes = [60.0, 95, 96, 127, 128, 175, 176, 200].map { placed(Self.all, 1.5, height: $0).marks.size }
    #expect(sizes == [8, 8, 9, 9, 12, 12, 14, 14])
    // no photo loses its stars as the strip gets higher
    for height in 96...200 { #expect(!placed(Self.all, 2.0 / 3, height: Double(height)).marks.isCompact, "\(height)") }
  }

  @Test func oneStarAndACount() {
    // the smallest strip has no room for five
    #expect(placed(Self.all, 1.5, height: 60).marks.isCompact)
    #expect(!placed(PhotoMarks(stars: 3, flag: .none, labels: []), 1.5, height: 60).marks.isCompact)
    // one is one
    #expect(!placed(PhotoMarks(stars: 1, flag: .none, labels: []), 0.1, height: 60).marks.isCompact)
  }

  @Test func inLineOnAFlatPhoto() throws {
    for height in [60.0, 96] {
      let (photo, marks) = placed(Self.all, 4, height: height)
      let label = try #require(marks.label), flag = try #require(marks.flag), stars = try #require(marks.stars)
      #expect(label.minY == stars.minY && flag.minY == stars.minY && abs(stars.midY - photo.midY) <= 0.5)
      #expect(label.maxX < stars.minX && stars.maxX < flag.minX)
    }
  }

  @Test func noneWithoutMarks() {
    let marks = placed(PhotoMarks(), 1.5, height: 96).marks
    #expect(marks.label == nil && marks.flag == nil && marks.stars == nil && !marks.isCompact)
  }

  @Test(arguments: [60.0, 61, 75, 95, 96, 127, 128, 133, 175, 176, 200]) func neverOverEachOther(height: Double) {
    let cell = CGRect(origin: .zero, size: FilmstripLayout(height: height).cell)
    for aspect in [nil, 0.05, 0.2, 1.0 / 3, 0.5, 2.0 / 3, 0.8, 1, 1.25, 1.5, 16.0 / 9, 2.4, 3, 3.6, 5, 20] as [Double?] {
      for stars in 0...5 {
        for flag in [PhotoFlag.none, .pick, .reject] {
          for labels in [[], [ColorLabel.blue]] as [Set<ColorLabel>] {
            let (photo, marks) = placed(PhotoMarks(stars: stars, flag: flag, labels: labels), aspect, height: height)
            let rects = [marks.label, marks.flag, marks.stars].compactMap(\.self)
            for (i, rect) in rects.enumerated() {
              // the strip has one size for all
              #expect(cell.contains(rect) && marks.size == MarksLayout.size(side: cell.width - 8))
              #expect(rects[(i + 1)...].allSatisfy { !$0.intersects(rect) }, "\(aspect ?? 0), \(stars), \(flag), \(labels)")
              // off the photo only where there is too little of it
              #expect(photo.contains(rect) || min(photo.width, photo.height) < 3.25 * marks.size)
            }
          }
        }
      }
    }
  }

  // MARK: in the grid, where the photo is the cell

  @Test func theyGrowWithTheRows() {
    let sizes = [50.0, 100, 112, 160, 200, 240, 400].map { MarksLayout.size(side: $0) }
    #expect(sizes == [8, 9, 12, 14, 14, 16, 16])
    for height in 100...400 {
      let photo = CGRect(x: 0, y: 0, width: (Double(height) * 2 / 3).rounded(), height: Double(height))
      let marks = MarksLayout(Self.all, on: photo, side: photo.height, within: photo)
      #expect(!marks.isCompact && marks.size == MarksLayout.size(side: photo.height), "\(height)")
    }
  }

  @Test(arguments: PhotoGridLayout.Style.allCases) func insideTheirCellAndNeverOverEachOther(style: PhotoGridLayout.Style) {
    let aspects = [0.05, 0.1, 0.2, 1.0 / 3, 0.5, 2.0 / 3, 0.8, 1, 1.25, 1.5, 16.0 / 9, 2.4, 5, 12, 20]
    for height in [100.0, 111, 150, 200, 300, 400] {
      for width in [460.0, 1500] {
        let grid = PhotoGridLayout(aspects, .init(style: style, width: width, rowHeight: height))
        for (place, aspect) in aspects.enumerated() {
          let cell = CGRect(origin: .zero, size: grid.frame(of: place).size)
          let photo = MarksLayout.photo(CGSize(width: 1000 * aspect, height: 1000), in: cell)
          for stars in [0, 1, 5] {
            let marks = MarksLayout(PhotoMarks(stars: stars, flag: .reject, labels: [.blue]), on: photo, side: cell.height, within: cell)
            let rects = [marks.label, marks.flag, marks.stars].compactMap(\.self)
            for (i, rect) in rects.enumerated() {
              // the ring lies around the cell
              #expect(cell.contains(rect), "\(height), \(width), \(aspect)")
              #expect(rects[(i + 1)...].allSatisfy { !$0.intersects(rect) }, "\(height), \(width), \(aspect)")
            }
          }
        }
      }
    }
  }
}
