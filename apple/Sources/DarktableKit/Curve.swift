import CDTEngine
import Foundation

/// how a curve runs between its nodes: darktable's spline types
/// (common/curve_tools.h), by the values its params store
public enum CurveInterpolation: Int, CaseIterable, Sendable {
  case cubicSpline = 0
  case centripetal = 1
  case monotonic = 2

  /// darktable's names for them (tonecurve.c, rgbcurve.c gui_init)
  public var label: String {
    switch self {
    case .cubicSpline: "Cubic spline"
    case .centripetal: "Centripetal spline"
    case .monotonic: "Monotonic spline"
    }
  }
}

public struct CurvePoint: Equatable, Sendable {
  public var x: Double
  public var y: Double
  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }
}

/// a curve of tone curve or rgb curve: its nodes, by ascending x, in 0...1
/// both ways. the edits keep darktable's rules: at most 20 nodes, at least
/// 2, and each node's x strictly between its neighbors'
public struct Curve: Equatable, Sendable {
  /// MAX_ANCHORS (common/curve_tools.h), the size of the params' arrays
  public static let maxNodes = 20
  /// darktable never deletes below two nodes (tonecurve.c
  /// dt_iop_tonecurve_sanity_check); its right-click resets an end node
  /// instead (rgbcurve.c, tonecurve.c button_press)
  public static let minNodes = 2
  /// how close in x a node may come to its neighbor
  /// (DT_IOP_RGBCURVE_MIN_X_DISTANCE, rgbcurve.c:36)
  public static let minimumGap = 0.0025

  public var nodes: [CurvePoint]
  public var interpolation: CurveInterpolation

  public init(nodes: [CurvePoint], interpolation: CurveInterpolation) {
    self.nodes = nodes
    self.interpolation = interpolation
  }

  /// the curve at `resolution` points evenly spaced from x 0 to 1, both
  /// included, as darktable renders it: the same function samples the
  /// module's table (dte_curve_sample)
  public func samples(_ resolution: Int) -> [Double] {
    guard resolution >= 2, !nodes.isEmpty, nodes.count <= Self.maxNodes else { return [] }
    let x = nodes.map { Float($0.x) }, y = nodes.map { Float($0.y) }
    var out = [Float](repeating: 0, count: resolution)
    guard dte_curve_sample(Int32(interpolation.rawValue), Int32(nodes.count), x, y, Int32(resolution), &out) == 0
    else { return [] }
    return out.map(Double.init)
  }

  /// the curve's value at x, as darktable renders it
  public func value(at x: Double) -> Double {
    let resolution = 4097
    let s = samples(resolution)
    guard !s.isEmpty else { return x }
    let at = min(max(x, 0), 1) * Double(resolution - 1)
    let i = min(Int(at), resolution - 2)
    return s[i] + (s[i + 1] - s[i]) * (at - Double(i))
  }

  /// add a node, in x order. nil when the curve is full, or the point is
  /// within minimumGap of a node in x. otherwise its index
  public mutating func insert(_ point: CurvePoint) -> Int? {
    guard nodes.count < Self.maxNodes else { return nil }
    let p = CurvePoint(x: Self.clamp(point.x), y: Self.clamp(point.y))
    guard !nodes.contains(where: { abs($0.x - p.x) <= Self.minimumGap }) else { return nil }
    let index = nodes.firstIndex { $0.x > p.x } ?? nodes.count
    nodes.insert(p, at: index)
    return index
  }

  /// move a node toward a point: into 0...1, and in x no closer than
  /// minimumGap to its neighbors, so the nodes keep their order
  public mutating func move(_ index: Int, to point: CurvePoint) {
    guard nodes.indices.contains(index) else { return }
    var lo = 0.0, hi = 1.0
    if index > 0 { lo = nodes[index - 1].x + Self.minimumGap }
    if index < nodes.count - 1 { hi = nodes[index + 1].x - Self.minimumGap }
    // a neighbor already closer than the gap (an old edit) pins the node
    let x = lo <= hi ? min(max(point.x, lo), hi) : nodes[index].x
    nodes[index] = CurvePoint(x: Self.clamp(x), y: Self.clamp(point.y))
  }

  /// delete a node. the first and last are not deleted but put back in
  /// their corners, (0, 0) and (1, 1), as darktable's right-click does;
  /// a node between is deleted. false if nothing changed
  @discardableResult
  public mutating func remove(_ index: Int) -> Bool {
    guard nodes.indices.contains(index) else { return false }
    if index == 0 || index == nodes.count - 1 {
      let corner = index == 0 ? 0.0 : 1.0
      let p = CurvePoint(x: corner, y: corner)
      guard nodes[index] != p else { return false }
      // the corner must stay clear of the neighbor, to keep the order
      if nodes.count > 1, abs(nodes[index == 0 ? 1 : index - 1].x - corner) <= Self.minimumGap { return false }
      nodes[index] = p
      return true
    }
    guard nodes.count > Self.minNodes else { return false }
    nodes.remove(at: index)
    return true
  }

  /// the node nearest a point within a distance, measured in units where
  /// the graph is `size` wide and high (points on screen), so that the
  /// reach is the same both ways
  public func node(near point: CurvePoint, within distance: Double, size: CGSize) -> Int? {
    var best: (index: Int, d: Double)?
    for (i, n) in nodes.enumerated() {
      let dx = (n.x - point.x) * size.width, dy = (n.y - point.y) * size.height
      let d = (dx * dx + dy * dy).squareRoot()
      if d <= distance, d < best?.d ?? .infinity { best = (i, d) }
    }
    return best?.index
  }

  private static func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
}

/// where a curve module keeps its curves in its params
public struct CurveLayout: Sendable {
  public let op: String
  /// the nodes, "name[channel][node].x" and ".y"
  public let nodes: String
  /// how many nodes each curve has, "name[channel]"
  public let counts: String
  /// each curve's interpolation, "name[channel]"
  public let types: String
  /// the mode choosing between linked channels (one curve) and
  /// independent ones
  public let mode: String
  /// the mode's value for independent channels, where every curve applies
  public let independent: Int
  /// the curves' names, by channel
  public let channels: [String]

  /// tone curve (tonecurve.c:96-110): L, a and b, independent in "Lab,
  /// independent channels" (DT_S_SCALE_MANUAL = 0)
  public static let tonecurve = CurveLayout(
    op: "tonecurve", nodes: "tonecurve", counts: "tonecurve_nodes", types: "tonecurve_type",
    mode: "tonecurve_autoscale_ab", independent: 0, channels: ["L", "a", "b"])
  /// rgb curve (rgbcurve.c:63-72): R, G and B, independent in "RGB,
  /// independent channels" (DT_S_SCALE_MANUAL_RGB = 1)
  public static let rgbcurve = CurveLayout(
    op: "rgbcurve", nodes: "curve_nodes", counts: "curve_num_nodes", types: "curve_type",
    mode: "curve_autoscale", independent: 1, channels: ["R", "G", "B"])

  public static func of(_ op: String) -> CurveLayout? {
    switch op {
    case "tonecurve": tonecurve
    case "rgbcurve": rgbcurve
    default: nil
    }
  }

  /// the curves that apply in a mode: all with independent channels, the
  /// first alone when linked, as darktable shows its tabs only then
  public func shownChannels(mode value: Double) -> [Int] {
    value.integer() == independent ? Array(channels.indices) : [0]
  }

  public func x(_ channel: Int, _ node: Int) -> String { "\(nodes)[\(channel)][\(node)].x" }
  public func y(_ channel: Int, _ node: Int) -> String { "\(nodes)[\(channel)][\(node)].y" }
  public func count(_ channel: Int) -> String { "\(counts)[\(channel)]" }
  public func type(_ channel: Int) -> String { "\(types)[\(channel)]" }

  /// clamped as the modules clamp it when committed (_tonecurve_nodes,
  /// _rgbcurve_nodes)
  private func nodeCount(_ channel: Int, _ value: (String) -> Double?) -> Int {
    (value(count(channel))?.integer() ?? 2).held(to: 1...Curve.maxNodes)
  }

  /// a channel's curve from the params' values
  public func curve(_ channel: Int, _ value: (String) -> Double?) -> Curve {
    let n = nodeCount(channel, value)
    let nodes = (0..<n).map { CurvePoint(x: value(x(channel, $0)) ?? 0, y: value(y(channel, $0)) ?? 0) }
    let type = value(type(channel))?.integer().flatMap(CurveInterpolation.init(rawValue:)) ?? .monotonic
    return Curve(nodes: nodes, interpolation: type)
  }

  /// the params' values that differ for a channel's new curve: its nodes
  /// and count. a slot a deletion leaves past the end is zeroed, as
  /// darktable does; its interpolation is set with interpolation(_:)
  public func changes(_ channel: Int, to curve: Curve, _ value: (String) -> Double?) -> [String: Double] {
    var out: [String: Double] = [:]
    func put(_ name: String, _ v: Double) {
      // the params hold floats: compare as stored
      if let old = value(name), Float(old) == Float(v) { return }
      out[name] = v
    }
    let before = nodeCount(channel, value)
    for (k, n) in curve.nodes.enumerated() {
      put(x(channel, k), n.x)
      put(y(channel, k), n.y)
    }
    for k in curve.nodes.count..<max(before, curve.nodes.count) {
      put(x(channel, k), 0)
      put(y(channel, k), 0)
    }
    put(count(channel), Double(curve.nodes.count))
    return out
  }

  /// every curve's interpolation: darktable's menu sets all three
  /// (tonecurve.c, rgbcurve.c interpolator_callback)
  public func interpolation(_ type: CurveInterpolation, _ value: (String) -> Double?) -> [String: Double] {
    var out: [String: Double] = [:]
    for c in channels.indices where value(self.type(c)) != Double(type.rawValue) {
      out[self.type(c)] = Double(type.rawValue)
    }
    return out
  }

  /// a channel's curve back to the module's default, interpolation
  /// included, as darktable's double-click resets one
  /// (rgbcurve.c, tonecurve.c button_press)
  public func reset(_ channel: Int, current: (String) -> Double?, defaults: (String) -> Double?) -> [String: Double] {
    var out = changes(channel, to: curve(channel, defaults), current)
    if let d = defaults(type(channel)), current(type(channel)) != d { out[type(channel)] = d }
    return out
  }

  /// switching to independent channels: rgb curve starts G and B from the
  /// linked curve when they are still straight (rgbcurve.c gui_changed,
  /// 373-399). tone curve leaves its a and b curves as they are
  public func independentStart(_ value: (String) -> Double?) -> [String: Double] {
    guard op == "rgbcurve" else { return [:] }
    func identity(_ c: Int) -> Bool { curve(c, value).nodes.allSatisfy { $0.x == $0.y } }
    guard identity(1), identity(2) else { return [:] }
    let first = curve(0, value)
    var out: [String: Double] = [:]
    for c in 1..<channels.count {
      // darktable copies every slot, not only the first curve's nodes
      for k in 0..<Curve.maxNodes {
        for name in [x, y] {
          let v = value(name(0, k)) ?? 0
          if value(name(c, k)) != v { out[name(c, k)] = v }
        }
      }
      if value(count(c)) != Double(first.nodes.count) { out[count(c)] = Double(first.nodes.count) }
      if value(type(c)) != Double(first.interpolation.rawValue) { out[type(c)] = Double(first.interpolation.rawValue) }
    }
    return out
  }
}
