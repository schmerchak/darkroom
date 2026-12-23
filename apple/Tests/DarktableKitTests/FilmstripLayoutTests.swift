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
