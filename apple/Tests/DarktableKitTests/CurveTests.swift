import Foundation
import Testing
@testable import DarktableKit

/// editing a curve's nodes as darktable's curve modules allow
/// (tonecurve.c, rgbcurve.c)
struct CurveEditingTests {
  func p(_ x: Double, _ y: Double) -> CurvePoint { CurvePoint(x: x, y: y) }
  var straight: Curve { Curve(nodes: [p(0, 0), p(1, 1)], interpolation: .monotonic) }

  @Test func aNodeIsAddedInXOrder() {
    var c = straight
    #expect(c.insert(p(0.5, 0.6)) == 1)
    #expect(c.insert(p(0.25, 0.2)) == 1)
    #expect(c.insert(p(0.75, 0.9)) == 3)
    #expect(c.nodes.map(\.x) == [0, 0.25, 0.5, 0.75, 1])
    // clamped into the graph
    var d = straight
    #expect(d.insert(p(0.4, 1.3)) == 1)
    #expect(d.nodes[1] == p(0.4, 1))
  }

  @Test func aFullCurveTakesNoNode() {
    var c = straight
    for k in 1...18 { #expect(c.insert(p(Double(k) / 19, 0.5)) != nil) }
    #expect(c.nodes.count == Curve.maxNodes)
    #expect(c.insert(p(0.51, 0.5)) == nil)
    #expect(c.nodes.count == 20)
  }

  @Test func noNodeIsAddedOnTopOfAnother() {
    var c = straight
    _ = c.insert(p(0.5, 0.5))
    #expect(c.insert(p(0.502, 0.1)) == nil)
    #expect(c.insert(p(0.001, 0.1)) == nil)
    #expect(c.nodes.count == 3)
  }

  @Test func aMovedNodeStaysBetweenItsNeighbors() {
    var c = straight
    _ = c.insert(p(0.5, 0.5))
    c.move(1, to: p(0.7, 0.8))
    #expect(c.nodes[1] == p(0.7, 0.8))
    // past the right neighbor: held just short of it, never across
    c.move(1, to: p(1.4, -0.5))
    #expect(abs(c.nodes[1].x - (1 - Curve.minimumGap)) < 1e-12 && c.nodes[1].y == 0)
    c.move(1, to: p(-1, 2))
    #expect(abs(c.nodes[1].x - Curve.minimumGap) < 1e-12 && c.nodes[1].y == 1)
    // the ends move within the graph
    c.move(0, to: p(-0.2, 0.3))
    #expect(c.nodes[0] == p(0, 0.3))
    c.move(2, to: p(0.9, 1.2))
    #expect(c.nodes[2] == p(0.9, 1))
    #expect(c.nodes.map(\.x) == c.nodes.map(\.x).sorted())
  }

  @Test func aNodeBetweenIsDeletedAndTheEndsGoBackToTheirCorners() {
    var c = straight
    _ = c.insert(p(0.3, 0.4))
    _ = c.insert(p(0.6, 0.7))
    var removed = c.remove(1)
    #expect(removed)
    #expect(c.nodes == [p(0, 0), p(0.6, 0.7), p(1, 1)])
    removed = c.remove(1)
    #expect(removed)
    #expect(c.nodes.count == Curve.minNodes)
    // the ends are reset, never deleted, as darktable's right-click does
    c.move(0, to: p(0.1, 0.2))
    c.move(1, to: p(0.8, 0.7))
    removed = c.remove(0)
    #expect(removed && c.nodes[0] == p(0, 0))
    removed = c.remove(1)
    #expect(removed && c.nodes[1] == p(1, 1))
    removed = c.remove(1)
    #expect(!removed)
    #expect(c.nodes.count == 2)
  }

  @Test func theNearestNodeIsFoundInScreenDistance() {
    var c = straight
    _ = c.insert(p(0.5, 0.5))
    let size = CGSize(width: 200, height: 100)
    #expect(c.node(near: p(0.52, 0.5), within: 6, size: size) == 1)
    // 0.05 of 100 pt is 5 pt, 0.05 of 200 pt is 10
    #expect(c.node(near: p(0.5, 0.55), within: 6, size: size) == 1)
    #expect(c.node(near: p(0.55, 0.5), within: 6, size: size) == nil)
    #expect(c.node(near: p(0.01, 0.02), within: 6, size: size) == 0)
  }
}

/// the curve as darktable samples it for its table
struct CurveSamplingTests {
  func p(_ x: Double, _ y: Double) -> CurvePoint { CurvePoint(x: x, y: y) }

  @Test func aStraightCurveIsTheIdentity() {
    for type in CurveInterpolation.allCases {
      let s = Curve(nodes: [p(0, 0), p(1, 1)], interpolation: type).samples(257)
      #expect(s.count == 257)
      for (i, v) in s.enumerated() { #expect(abs(v - Double(i) / 256) < 2e-5, "\(type) \(i)") }
    }
  }

  @Test func theCurvePassesThroughItsNodesAndIsFlatPastTheEnds() {
    let c = Curve(nodes: [p(0.1, 0.2), p(0.4, 0.7), p(0.8, 0.85)], interpolation: .monotonic)
    for n in c.nodes { #expect(abs(c.value(at: n.x) - n.y) < 1e-3, "\(n)") }
    #expect(abs(c.value(at: 0) - 0.2) < 1e-4 && abs(c.value(at: 0.05) - 0.2) < 1e-4)
    #expect(abs(c.value(at: 1) - 0.85) < 1e-4 && abs(c.value(at: 0.95) - 0.85) < 1e-4)
    // monotonic never overshoots between rising nodes. one step of the
    // table (1/65536) may: CurveDataSample truncates past the last node
    // and rounds before it
    let s = c.samples(1001)
    #expect(zip(s, s.dropFirst()).allSatisfy { $0 <= $1 + 1.0 / 65536 })
  }

  @Test func theInterpolationsDiffer() {
    let nodes = [p(0, 0), p(0.2, 0.6), p(0.3, 0.65), p(1, 1)]
    let cubic = Curve(nodes: nodes, interpolation: .cubicSpline).samples(101)
    let mono = Curve(nodes: nodes, interpolation: .monotonic).samples(101)
    #expect(zip(cubic, mono).contains { abs($0 - $1) > 0.01 })
    // a natural cubic spline overshoots past a steep rise
    #expect(cubic.max()! > mono.max()! - 1e-9)
  }
}

/// where the curves live in tone curve's and rgb curve's params
struct CurveLayoutTests {
  func p(_ x: Double, _ y: Double) -> CurvePoint { CurvePoint(x: x, y: y) }

  /// a params store: tonecurve's defaults (tonecurve.c init)
  func toneDefaults() -> [String: Double] {
    let l = CurveLayout.tonecurve
    var v: [String: Double] = [:]
    for c in 0..<3 {
      for k in 0..<20 { v[l.x(c, k)] = 0; v[l.y(c, k)] = 0 }
      v[l.type(c)] = 2
    }
    v[l.count(0)] = 2; v[l.count(1)] = 3; v[l.count(2)] = 3
    v[l.x(0, 1)] = 1; v[l.y(0, 1)] = 1
    for c in 1...2 { v[l.x(c, 1)] = 0.5; v[l.y(c, 1)] = 0.5; v[l.x(c, 2)] = 1; v[l.y(c, 2)] = 1 }
    return v
  }

  @Test func curvesAreReadFromTheParams() {
    let v = toneDefaults()
    let l = CurveLayout.tonecurve
    #expect(l.curve(0) { v[$0] } == Curve(nodes: [p(0, 0), p(1, 1)], interpolation: .monotonic))
    #expect(l.curve(1) { v[$0] }.nodes == [p(0, 0), p(0.5, 0.5), p(1, 1)])
    #expect(l.shownChannels(mode: 3) == [0])
    #expect(l.shownChannels(mode: 0) == [0, 1, 2])
    #expect(CurveLayout.rgbcurve.shownChannels(mode: 0) == [0])
    #expect(CurveLayout.rgbcurve.shownChannels(mode: 1) == [0, 1, 2])
  }

  @Test func onlyWhatChangedIsWritten() {
    var v = toneDefaults()
    let l = CurveLayout.tonecurve
    var c = l.curve(0) { v[$0] }
    _ = c.insert(p(0.5, 0.6))
    let added = l.changes(0, to: c) { v[$0] }
    // the new node, the end node shifted to slot 2, and the count
    #expect(added == [l.x(0, 1): 0.5, l.y(0, 1): 0.6, l.x(0, 2): 1, l.y(0, 2): 1, l.count(0): 3])
    v.merge(added) { $1 }
    c.move(1, to: p(0.5, 0.7))
    #expect(l.changes(0, to: c) { v[$0] } == [l.y(0, 1): 0.7])
    v[l.y(0, 1)] = 0.7
    // a deletion zeroes the slot it leaves, as darktable does
    c.remove(1)
    #expect(l.changes(0, to: c) { v[$0] } == [l.x(0, 1): 1, l.y(0, 1): 1, l.x(0, 2): 0, l.y(0, 2): 0, l.count(0): 2])
  }

  @Test func theInterpolationIsSetForEveryCurve() {
    let v = toneDefaults()
    let l = CurveLayout.tonecurve
    #expect(l.interpolation(.cubicSpline) { v[$0] } == [l.type(0): 0, l.type(1): 0, l.type(2): 0])
    #expect(l.interpolation(.monotonic) { v[$0] }.isEmpty)
  }

  @Test func aCurveIsResetToItsDefault() {
    let d = toneDefaults()
    var v = d
    let l = CurveLayout.tonecurve
    v[l.count(1)] = 4; v[l.x(1, 1)] = 0.3; v[l.y(1, 1)] = 0.6; v[l.x(1, 2)] = 0.5; v[l.x(1, 3)] = 1; v[l.y(1, 3)] = 1
    v[l.type(1)] = 0
    v.merge(l.reset(1, current: { v[$0] }, defaults: { d[$0] })) { $1 }
    #expect(l.curve(1) { v[$0] } == l.curve(1) { d[$0] })
    // the other curves are left alone
    #expect(l.curve(0) { v[$0] } == l.curve(0) { d[$0] })
  }

  @Test func independentRGBStartsFromTheLinkedCurve() {
    let l = CurveLayout.rgbcurve
    var v: [String: Double] = [:]
    for c in 0..<3 {
      for k in 0..<20 { v[l.x(c, k)] = 0; v[l.y(c, k)] = 0 }
      v[l.count(c)] = 2; v[l.type(c)] = 2
      v[l.x(c, 1)] = 1; v[l.y(c, 1)] = 1
    }
    v[l.count(0)] = 3; v[l.x(0, 1)] = 0.4; v[l.y(0, 1)] = 0.6; v[l.x(0, 2)] = 1; v[l.y(0, 2)] = 1
    v.merge(l.independentStart { v[$0] }) { $1 }
    #expect(l.curve(1) { v[$0] } == l.curve(0) { v[$0] })
    #expect(l.curve(2) { v[$0] } == l.curve(0) { v[$0] })
    // a G curve already edited keeps both as they are (rgbcurve.c:385-387)
    v[l.y(1, 1)] = 0.2
    v[l.y(0, 1)] = 0.9
    #expect(l.independentStart { v[$0] }.isEmpty)
    // tone curve's a and b curves never follow L
    #expect(CurveLayout.tonecurve.independentStart { _ in 0.5 }.isEmpty)
  }
}

/// the engine's access to the curves, and the drawn curve against the render
@Suite(.serialized) @MainActor
struct CurveEngineTests {
  @Test func theNodesAreListedByPath() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let tone = try #require(session.modules().first { $0.op == "tonecurve" })
    let names = Set(tone.arrayFields.map(\.name))
    #expect(names.contains("tonecurve[0][0].x") && names.contains("tonecurve[2][19].y"))
    #expect(names.contains("tonecurve_nodes[2]") && names.contains("tonecurve_type[1]"))
    #expect(names.count == 3 * 20 * 2 + 3 + 3)
    let l = CurveLayout.tonecurve
    let value = { (n: String) in tone.arrayFields.first { $0.name == n }?.value }
    // tonecurve.c init(): L straight in two nodes, a and b in three
    #expect(l.curve(0, value).nodes == [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)])
    #expect(l.curve(1, value).nodes.map(\.x) == [0, 0.5, 1])
    #expect(l.curve(1, value).interpolation == .monotonic)
    let rgb = try #require(session.modules().first { $0.op == "rgbcurve" })
    #expect(rgb.arrayFields.contains { $0.name == "curve_nodes[1][3].y" })
    // big tables are still left out
    let mapping = try #require(session.modules().first { $0.op == "colormapping" })
    #expect(!mapping.arrayFields.contains { $0.name.hasPrefix("source_ihist") || $0.name.hasPrefix("target_hist") })
  }

  @Test func aNodeIsQueuedAndReadBackByPath() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 300, height: 200)
    #expect(session.set(op: "tonecurve", field: "tonecurve[1][1].y", value: 0.6))
    #expect(session.get(op: "tonecurve", field: "tonecurve[1][1].y") == 0.6)
    _ = try #require(session.render())
    #expect(session.get(op: "tonecurve", field: "tonecurve[1][1].y").map { abs($0 - 0.6) < 1e-6 } == true)
    // the neighbors in memory are untouched
    #expect(session.get(op: "tonecurve", field: "tonecurve[1][1].x") == 0.5)
    #expect(session.get(op: "tonecurve", field: "tonecurve[1][2].y") == 1)
    #expect(session.get(op: "tonecurve", field: "tonecurve[0][1].y") == 1)
    // rgb curve's range is 0...1
    #expect(session.set(op: "rgbcurve", field: "curve_nodes[2][1].x", value: 1.5))
    #expect(session.get(op: "rgbcurve", field: "curve_nodes[2][1].x") == 1)
  }

  @Test func onlyRealPathsAreFields() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    for name in ["tonecurve[3][0].x", "tonecurve[0][20].x", "tonecurve[0][0].z", "tonecurve[0][0]",
                 "tonecurve[0].x", "tonecurve[0][0].x[0]", "tonecurve[0][0]x", "tonecurve.x",
                 "tonecurve[0][0].", "tonecurve_nodes[0].x", "tonecurve_nodes"] {
      #expect(!session.set(op: "tonecurve", field: name, value: 0.5), "\(name)")
      #expect(session.get(op: "tonecurve", field: name) == nil, "\(name)")
    }
  }

  /// rgb curve with independent channels maps each channel through its
  /// curve's table (rgbcurve.c process): what the module puts out, read
  /// as the next module's input, is what the drawn curve says
  @Test func theDrawnCurveIsWhatRenders() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 300, height: 200)
    let modules = session.modules()
    let at = try #require(modules.firstIndex { $0.op == "rgbcurve" })
    // the module after it in the pipe: its input is rgb curve's output
    let next = modules[at + 1].op
    let l = CurveLayout.rgbcurve
    let red = Curve(nodes: [CurvePoint(x: 0, y: 0.05), CurvePoint(x: 0.1, y: 0.3), CurvePoint(x: 0.5, y: 0.6),
                            CurvePoint(x: 1, y: 0.9)], interpolation: .cubicSpline)
    let green = Curve(nodes: [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.2, y: 0.05), CurvePoint(x: 1, y: 1)],
                      interpolation: .monotonic)
    let current = { (n: String) in session.get(op: "rgbcurve", field: n) }
    session.batch {
      session.set(op: "rgbcurve", field: l.mode, value: 1)
      for (name, v) in l.changes(0, to: red, current) { session.set(op: "rgbcurve", field: name, value: v) }
      session.set(op: "rgbcurve", field: l.type(0), value: 0)
      for (name, v) in l.changes(1, to: green, current) { session.set(op: "rgbcurve", field: name, value: v) }
    }
    _ = try #require(session.render())
    let input = try #require(session.moduleInput(op: "rgbcurve", maxSize: 128))
    let output = try #require(session.moduleInput(op: next, maxSize: 128))
    #expect(input.width == output.width && input.height == output.height)
    let r = red.samples(4097), g = green.samples(4097)
    func drawn(_ s: [Double], _ x: Float) -> Double {
      let at = Double(x) * 4096
      let i = min(Int(at), 4095)
      return s[i] + (s[i + 1] - s[i]) * (at - Double(i))
    }
    var checked = 0, worst = 0.0
    for i in stride(from: 0, to: input.pixels.count, by: 4) {
      for (c, s) in [(0, r), (1, g)] {
        let x = input.pixels[i + c]
        // below the end node: past it the module extrapolates
        guard x > 0.001, x < 0.99 else { continue }
        worst = max(worst, abs(drawn(s, x) - Double(output.pixels[i + c])))
        checked += 1
      }
    }
    #expect(checked > 1000)
    #expect(worst < 2e-3, "worst \(worst)")
  }

  @Test func middleGrayMapsBothWays() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let values = [0.0, 0.18, 0.5, 1.0]
    let lab = try #require(session.middleGrey(op: "rgbcurve", values, compensate: true))
    // linear Rec.2020: 18% gray is Lab L 49.5
    #expect(abs(lab[1] - 0.4950) < 2e-3, "\(lab)")
    #expect(abs(lab[3] - 1) < 1e-3)
    let back = try #require(session.middleGrey(op: "rgbcurve", lab, compensate: false))
    for (a, b) in zip(values, back) { #expect(abs(a - b) < 1e-4) }
  }
}
