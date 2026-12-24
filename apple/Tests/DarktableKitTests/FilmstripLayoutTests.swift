import CoreGraphics
import Testing
@testable import DarktableKit

struct FilmstripLayoutTests {
  let layout = FilmstripLayout(height: 96)

  @Test func theHeightIsKeptInBounds() {
    #expect(FilmstripLayout(height: 10).height == 60 && FilmstripLayout(height: 500).height == 200)
    #expect(FilmstripLayout(height: 60).side > 0)
  }

  @Test func whatIsInSight() {
    #expect(layout.places(from: 0, to: 700, of: 0).isEmpty)
    for from in stride(from: 0.0, to: 900, by: 7) {
      let places = layout.places(from: from, to: from + 300, of: 12)
      let seen = (0..<12).filter { layout.frame(of: $0).maxX > from && layout.frame(of: $0).minX < from + 300 }
      #expect(Set(seen).isSubset(of: Set(places)) && places.count <= seen.count + 2)
    }
    // scrolled past the end, as a trackpad does
    #expect(layout.places(from: 5000, to: 5300, of: 12).isEmpty)
    #expect(layout.places(from: -300, to: -10, of: 12).isEmpty)
  }

  @Test func theNearestAreFirst() {
    #expect(layout.near(4..<7, of: 9) == [7, 3, 8, 2, 1])
    #expect(layout.near(0..<3, of: 3) == [])
  }

  @Test(arguments: [40.0, 100, 250, 1000]) func theShownOneIsInSight(width: Double) {
    for place in 0..<50 {
      for from in [0.0, 400, 3000] {
        let to = layout.offset(showing: place, from: from, width: width, of: 50)
        let frame = layout.frame(of: place)
        #expect(to >= 0 && to <= max(layout.width(of: 50) - width, 0))
        #expect(frame.width > width || (frame.minX >= to && frame.maxX <= to + width))
        // there already: it stays
        #expect(layout.offset(showing: place, from: to, width: width, of: 50) == to)
      }
    }
  }

  @Test func theNextOneShowsToo() {
    let to = layout.offset(showing: 10, from: 0, width: 500, of: 50)
    #expect(layout.frame(of: 11).maxX <= to + 500 && layout.frame(of: 9).minX >= to)
  }

  @Test func theEdgeDragged() {
    #expect(FilmstripLayout.dragged(from: 96, up: 20) == (116, true))
    #expect(FilmstripLayout.dragged(from: 96, up: 500) == (200, true))
    #expect(FilmstripLayout.dragged(from: 96, up: -50) == (60, true))
    #expect(FilmstripLayout.dragged(from: 96, up: -70) == (60, false))
  }
}

/// a photo's marks on it as it is drawn in the strip
struct FilmstripMarksTests {
  static let all = PhotoMarks(stars: 5, flag: .pick, labels: [.red])

  func placed(_ marks: PhotoMarks, _ aspect: Double?, height: Double) -> (photo: CGRect, marks: FilmstripMarks) {
    let side = FilmstripLayout(height: height).side
    let photo = FilmstripLayout.photo(aspect.map { CGSize(width: 1000 * $0, height: 1000) }, in: CGRect(x: 4, y: 4, width: side, height: side))
    return (photo, FilmstripMarks(marks, on: photo, side: side))
  }

  @Test func thePhotoHasTheWholeHeight() {
    let strip = FilmstripLayout(height: 96)
    #expect(strip.side == 80 && strip.cell == CGSize(width: 88, height: 88))
    let square = CGRect(x: 4, y: 4, width: strip.side, height: strip.side)
    #expect(FilmstripLayout.photo(nil, in: square) == square)
    #expect(FilmstripLayout.photo(CGSize(width: 512, height: 256), in: square) == CGRect(x: 4, y: 24, width: 80, height: 40))
    #expect(FilmstripLayout.photo(CGSize(width: 256, height: 512), in: square) == CGRect(x: 24, y: 4, width: 40, height: 80))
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
              #expect(cell.contains(rect))
              #expect(rects[(i + 1)...].allSatisfy { !$0.intersects(rect) }, "\(aspect ?? 0), \(stars), \(flag), \(labels)")
              // off the photo only where there is too little of it
              #expect(photo.contains(rect) || min(photo.width, photo.height) < 3.25 * marks.size)
            }
          }
        }
      }
    }
  }
}
