import Foundation
import Testing
@testable import DarktableKit

/// Adjust's Whites and Blacks with film on: the ends of a tone curve after
/// spektrafilm, measured from the paper's own white and black
struct FilmLevelsTests {
  typealias Levels = FilmLevels
  /// Double-X on 2302, and Ultra Endura, the darkest white in the pack
  static let print2302 = StockTones(light: 0.749, dark: 0.0028)
  static let ultra = StockTones(light: 0.592, dark: 0.0017)

  /// the curve as darktable samples it, at a linear luminance
  func out(_ values: [String: Double], _ y: Double) throws -> Double {
    let count = Int(values["tonecurve_nodes[0]"] ?? 0)
    let nodes = (0..<count).map { (values["tonecurve[0][\($0)].x"]!, values["tonecurve[0][\($0)].y"]!) }
    let curve = Curve(nodes: nodes.map { .init(x: $0.0, y: $0.1) }, interpolation: .monotonic)
    try #require(!curve.samples(2).isEmpty)
    return curve.value(at: StockTones.lightness(y))
  }

  @Test func halfwayThePapersWhiteIsDisplayWhiteAndThenItClips() throws {
    for tones in [Self.print2302, Self.ultra] {
      let half = Levels.curve(.init(whites: 0.5, blacks: 0), tones: tones)
      #expect(try out(half, tones.light) > 0.998)
      #expect(try out(half, tones.light * 0.9) < 0.99)
      let full = Levels.curve(.init(whites: 1, blacks: 0), tones: tones)
      #expect(try out(full, tones.light * 0.8) > 0.998)
      // to the left the paper dims
      let down = Levels.curve(.init(whites: -1, blacks: 0), tones: tones)
      #expect(try out(down, tones.light) < StockTones.lightness(tones.light) - 0.05)
    }
  }

  @Test func blacksMirrorWhites() throws {
    let tones = Self.print2302
    let half = Levels.curve(.init(whites: 0, blacks: -0.5), tones: tones)
    #expect(try out(half, tones.dark) < 0.002)
    let up = Levels.curve(.init(whites: 0, blacks: 1), tones: tones)
    #expect(try out(up, tones.dark) > StockTones.lightness(tones.dark) + 0.05)
  }

  @Test func midGrayStays() throws {
    for whites in [-1.0, -0.5, 0.5, 1] {
      for blacks in [-1.0, 0, 1] {
        let v = Levels.curve(.init(whites: whites, blacks: blacks), tones: Self.print2302)
        #expect(abs(try out(v, 0.1842) - 0.5) < 0.004)
      }
    }
  }

  @Test func thePositionsReadBackFromTheCurve() {
    for tones in [Self.print2302, Self.ultra, StockTones(light: 1.2, dark: 0)] {
      for p in [-1.0, -0.7, -0.5, -0.2, 0, 0.2, 0.5, 0.8, 1] {
        let set = Levels.Positions(whites: p, blacks: -p)
        let back = Levels.positions(Levels.curve(set, tones: tones), tones: tones)
        #expect(abs(back.whites - p) < 1e-6 && abs(back.blacks + p) < 1e-6)
      }
    }
    // an untouched curve is exactly 0
    #expect(Levels.positions(Levels.curve(.init(), tones: Self.ultra), tones: Self.print2302).isZero)
  }

  @Test func nodesTheUserAddedBetweenTheEndsStay() {
    var v = Levels.curve(.init(whites: 0.5, blacks: 0), tones: Self.print2302)
    // a node drawn into our curve in the module
    v["tonecurve_nodes[0]"] = 4
    v["tonecurve[0][3].x"] = v["tonecurve[0][2].x"]
    v["tonecurve[0][3].y"] = v["tonecurve[0][2].y"]
    v["tonecurve[0][2].x"] = 0.8
    v["tonecurve[0][2].y"] = 0.7
    let change = Levels.setting(.init(whites: 1, blacks: -0.5), values: v, tones: Self.print2302)
    #expect(change["tonecurve[0][2].x"] == nil && change["tonecurve_nodes[0]"] == nil)
    #expect((change["tonecurve[0][3].x"] ?? 0) > 0.8)
    #expect((change["tonecurve[0][0].x"] ?? 0) > 0)
  }

  @Test func thePapersTonesAreItsOwnOrTheScansOrATypicalOne() {
    let paper = SpektrafilmTests.bwPaper, slide = SpektrafilmTests.velvia
    var pack = SpektrafilmTests.pack
    let trix = ["film_hash": Double(SpektrafilmTests.trix.hash)]
    #expect(pack.tones(trix) == .typical)
    pack.tones = [paper.hash: Self.print2302, slide.hash: Self.ultra]
    #expect(pack.tones(trix) == Self.print2302)
    #expect(pack.tones(["film_hash": Double(slide.hash), "scan_film": 1]) == Self.ultra)
    // the module's own output gains move the white too
    #expect(abs(pack.tones(trix.merging(["output_scale": 1.3]) { $1 }).light - 1.3 * 0.749) < 1e-9)
  }

  @Test func theCurveIsFoundByItsNameNeverAnothers() {
    func curve(_ instance: Int, _ name: String?) -> ModuleInfo {
      AdjustTests.module("tonecurve", instance: instance, multiName: name)
    }
    #expect(Levels.instance(in: [curve(0, nil), curve(1, "mine")]) == nil)
    #expect(Levels.instance(in: [curve(0, nil), curve(1, Levels.name), curve(2, nil)])?.instance == 1)
  }
}

/// the engine's side: an instance set up in the batch that makes it, and
/// the tones, looked up from the real pack where the app has one
@Suite(.serialized) @MainActor
struct FilmLevelsEngineTests {
  func session() throws -> EditSession {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 400, height: 300)
    _ = try #require(s.render())
    return s
  }

  /// what the app queues when a slider first leaves 0
  func make(_ s: EditSession, _ p: FilmLevels.Positions, tones: StockTones) {
    s.batch {
      #expect(s.newInstance(op: FilmLevels.op, duplicate: false))
      #expect(s.renameInstance(op: FilmLevels.op, instance: EditSession.newest, name: FilmLevels.name))
      for (field, value) in FilmLevels.curve(p, tones: tones) {
        #expect(s.set(op: FilmLevels.op, instance: EditSession.newest, field: field, value: value))
      }
    }
  }

  @Test func theNewestInstanceIsNamedAndSetInTheBatchThatMakesIt() throws {
    let s = try session()
    // a curve of the user's own
    #expect(s.set(op: "tonecurve", field: "tonecurve[0][1].y", value: 0.9))
    let own = try #require(s.render())
    let p = FilmLevels.Positions(whites: 0.5, blacks: -0.25)
    make(s, p, tones: .typical)
    // a drag's next tick, before the app has read the modules back
    #expect(s.set(op: "tonecurve", instance: EditSession.newest, field: "tonecurve[0][0].x", value: 0.03))
    s.sync()
    let curves = s.modules().filter { $0.op == "tonecurve" }
    #expect(curves.count == 2)
    let made = try #require(FilmLevels.instance(in: curves))
    #expect(made.instance == 1 && made.enabled && made.multiNameHandEdited)
    let values = Dictionary(made.arrayFields.map { ($0.name, $0.value) }) { a, _ in a }
    #expect(abs(FilmLevels.positions(values, tones: .typical).whites - 0.5) < 1e-4)
    #expect(abs((values["tonecurve[0][0].x"] ?? 0) - 0.03) < 1e-6)
    // the user's is as it was
    let first = try #require(curves.first { $0.instance == 0 })
    #expect(abs((first.arrayFields.first { $0.name == "tonecurve[0][1].y" }?.value ?? 0) - 0.9) < 1e-6)
    // switched off, the image is the same to the bit
    #expect(s.setEnabled(op: "tonecurve", instance: 1, false))
    let off = try #require(s.render())
    #expect(off.pixels.elementsEqual(own.pixels))
  }

  @Test func theNewestInstanceUndoneTakesNoMoreValues() throws {
    let s = try session()
    #expect(!s.set(op: "nosuch", instance: EditSession.newest, field: "x", value: 1))
    let before = s.checkpoint()
    make(s, .init(whites: 1), tones: .typical)
    s.sync()
    s.restore(before)
    // a tick that was on its way
    _ = s.set(op: "tonecurve", instance: EditSession.newest, field: "tonecurve[0][0].x", value: 0.03)
    s.sync()
    let curves = s.modules().filter { $0.op == "tonecurve" }
    #expect(curves.map(\.instance) == [0])
    #expect(curves.first?.enabled == false)
    #expect(curves.first?.arrayFields.first { $0.name == "tonecurve[0][0].x" }?.value == 0)
  }
}
