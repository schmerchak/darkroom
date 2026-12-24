import AppKit
import DarktableKit
import SwiftUI

/// tone curve's and rgb curve's curves, edited on a graph. introspection
/// gives their nodes no control: they are arrays of x and y per curve.
/// the graph follows what Apple's editors do (Final Cut Pro's color
/// curves, Pixelmator Pro's curves): click to add a point, drag it, drag
/// it off the graph or press Delete to remove it; a double-click removes
/// one too. darktable's own rules hold: at most 20 nodes, the end nodes go
/// back to their corners instead of being removed (Curve)
struct CurveControls: View {
  let model: EditorModel
  let module: ModuleState
  let layout: CurveLayout
  @State private var channel = 0

  private func value(_ name: String) -> Double? { module.field(named: name)?.value }

  var body: some View {
    let mode = module.field(named: layout.mode)
    let channels = layout.shownChannels(mode: mode?.value ?? 0)
    let shown = channels.contains(channel) ? channel : channels[0]
    if let mode {
      Picker(DisplayText.sentence(mode.info.label), selection: Binding(
        get: { mode.value.integer() ?? .min },
        set: { model.setCurveMode(module, layout, Double($0)) })) {
        ForEach(mode.info.options.filter { !$0.legacy }, id: \.value) {
          Text(DisplayText.sentence($0.label)).tag($0.value)
        }
      }
      .readableLabel()
    }
    // the curve, which channel's it is and its reset are one setting
    VStack(alignment: .leading, spacing: 8) {
      if channels.count > 1 {
        Picker("Curve", selection: Binding(get: { shown }, set: { channel = $0 })) {
          ForEach(channels, id: \.self) { Text(layout.channels[$0]).tag($0) }
        }
        .pickerStyle(.segmented)
        .tint(.neutralSelection)
      }
      CurveGraph(
        curve: layout.curve(shown, value),
        // darktable draws it only while the module is on (rgbcurve.c:891,
        // tonecurve.c:1509); the engine has none then
        histogram: module.enabled ? model.curveHistograms[module.id] : nil,
        shape: layout.histogram(channel: shown, independent: channels.count > 1),
        others: channels.filter { $0 != shown }.map { layout.curve($0, value) },
        label: "\(DisplayText.sentence(module.info.name))\(channels.count > 1 ? ", \(layout.channels[shown])" : "")",
        press: { model.controls.hold() },
        change: { curve in
          let values = layout.changes(shown, to: curve, value)
          if !values.isEmpty { model.set(module, values, action: module.title) }
        },
        opened: model.opened)
        .aspectRatio(1, contentMode: .fit)
        // the graph's edges on the panel's margins, its points past them
        .padding(-CurveGraphView.inset)
        .help("Click to add a point and drag it. Drag a point off the graph, double-click it or press Delete to remove it.")
      HStack {
        Spacer()
        Button(channels.count > 1 ? "Reset \(layout.channels[shown])" : "Reset Curve") {
          let values = layout.reset(shown, current: value) { name in
            module.field(named: name)?.info.defaultValue
          }
          if !values.isEmpty { model.set(module, values, action: "Reset Curve") }
        }
        .disabled(layout.reset(shown, current: value) { module.field(named: $0)?.info.defaultValue }.isEmpty)
      }
    }

    let type = layout.curve(shown, value).interpolation
    Picker("Interpolation", selection: Binding(
      get: { type },
      set: { new in
        let values = layout.interpolation(new, value)
        if !values.isEmpty { model.set(module, values, action: "Interpolation") }
      })) {
      ForEach(CurveInterpolation.allCases, id: \.self) { Text($0.label).tag($0) }
    }
    .help("How the curve runs between its points, for every channel. Monotonic never overshoots.")
    .readableLabel()
    if let compensate = module.field(named: "compensate_middle_grey") {
      Toggle("Compensate middle gray", isOn: Binding(
        get: { compensate.value != 0 },
        set: { model.setCompensateMiddleGray(module, layout, $0) }))
      .tint(.neutralControl)
      .help("Scale the graph so middle gray sits at its center. The curve keeps its effect.")
    }
  }
}

/// the graph, drawn and edited in an AppKit view: it needs the click count
/// for a double-click, the keyboard for Delete, and drags that start on
/// a point or on empty space alike
struct CurveGraph: NSViewRepresentable {
  let curve: Curve
  /// the module's input histogram, behind the curve
  let histogram: CurveHistogram?
  let shape: CurveHistogramShape
  /// the module's other curves, drawn faintly
  let others: [Curve]
  /// what VoiceOver calls it
  let label: String
  /// a press on the graph: what changes until it ends is one step of undo
  let press: () -> HeldControls.Hold
  /// the curve as the pointer left it, on every move
  let change: (Curve) -> Void
  /// which photo's it is
  let opened: Int

  func makeNSView(context: Context) -> CurveGraphView { CurveGraphView() }

  func updateNSView(_ view: CurveGraphView, context: Context) {
    view.press = press
    view.change = change
    view.others = others
    view.histogram = histogram.map { ($0, shape) }
    view.setAccessibilityLabel(label)
    view.curve = curve
    if view.opened != opened { view.opened = opened }
  }
}

final class CurveGraphView: NSView {
  /// the curve as the module has it
  var curve = Curve(nodes: [], interpolation: .monotonic) {
    didSet {
      if curve != oldValue, drag == nil {
        if let s = selected, !curve.nodes.indices.contains(s) { selected = nil }
        needsDisplay = true
      }
    }
  }
  var others: [Curve] = [] {
    didSet { if others != oldValue { needsDisplay = true } }
  }
  /// the module's input histogram and what of it to show. it is the
  /// curve's input, so a drag leaves it as it is; it changes after the
  /// full-resolution passes that bring a new one
  var histogram: (CurveHistogram, CurveHistogramShape)? {
    didSet {
      if histogram?.0 != oldValue?.0 || histogram?.1 != oldValue?.1 {
        heights = histogram.map { $0.heights(of: $1.channels) }
        needsDisplay = true
      }
    }
  }
  private var heights: [Double]?
  var press: (() -> HeldControls.Hold)?
  var change: (Curve) -> Void = { _ in }
  /// of the press under way, or of `added`
  private var hold: HeldControls.Hold?

  /// a point a click just added without moving it: its step stays open
  /// for a double-click's interval, so that the double-click removing it
  /// takes the click back instead of making two steps of undo
  private var added: (index: Int, closing: DispatchWorkItem)?

  /// a point picked in the last photo's curve is not picked in this one's,
  /// nor dragged
  var opened = 0 {
    didSet {
      letGo()
      selected = nil
      needsDisplay = true
    }
  }
  /// the point Delete removes
  private var selected: Int?
  /// a press under way: the curve when it started, the point it holds,
  /// and the point's offset from the pointer, so that it does not jump
  private var drag: (start: Curve, index: Int, offset: CGVector, added: Bool)?
  /// what the drag has made of the curve so far: drawn at once, ahead of
  /// the module
  private var dragged: Curve?

  /// room around the graph for the points on its edges
  static let inset: CGFloat = 6
  /// how near a point a click must be to take it, in points
  private let reach: CGFloat = 7
  /// how far past the graph a point must be dragged to be removed
  private let offGraph: CGFloat = 16

  override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
  }

  required init?(coder: NSCoder) { fatalError() }

  override var acceptsFirstResponder: Bool { true }
  override var isFlipped: Bool { false }

  private var graph: CGRect { bounds.insetBy(dx: Self.inset, dy: Self.inset) }

  private func point(_ p: CGPoint) -> CurvePoint {
    CurvePoint(x: Double((p.x - graph.minX) / graph.width), y: Double((p.y - graph.minY) / graph.height))
  }

  private func location(_ p: CurvePoint) -> CGPoint {
    CGPoint(x: graph.minX + CGFloat(p.x) * graph.width, y: graph.minY + CGFloat(p.y) * graph.height)
  }

  private func nearest(_ p: CGPoint) -> Int? {
    curve.node(near: point(p), within: Double(reach), size: graph.size)
  }

  /// the step under way closes, of a press or a click that added a point
  func letGo() {
    drag = nil
    dragged = nil
    added?.closing.cancel()
    added = nil
    hold?.end()
    hold = nil
  }

  /// gone while it is pressed, as with its module collapsed: it never hears
  /// the release. the list keeps the view for a while, out of the window
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { letGo() }
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    let p = convert(event.locationInWindow, from: nil)
    if event.clickCount >= 2 {
      let i = nearest(p)
      if let added, i == added.index {
        hold?.cancel()
        letGo()
        selected = nil
        needsDisplay = true
        return
      }
      letGo()
      guard let i else { return }
      var c = curve
      if c.remove(i) { commit(c) }
      selected = nil
      needsDisplay = true
      return
    }
    letGo()
    hold = press?()
    if let i = nearest(p) {
      let at = location(curve.nodes[i])
      drag = (curve, i, CGVector(dx: at.x - p.x, dy: at.y - p.y), false)
      selected = i
    } else {
      var c = curve
      guard let i = c.insert(point(p)) else { return letGo() }
      drag = (c, i, .zero, true)
      selected = i
      dragged = c
      change(c)
    }
    needsDisplay = true
  }

  override func mouseDragged(with event: NSEvent) {
    guard let drag, isHeld else { return }
    let p = convert(event.locationInWindow, from: nil)
    let target = CGPoint(x: p.x + drag.offset.dx, y: p.y + drag.offset.dy)
    var c = drag.start
    // off the graph a point between the ends is removed, as long as the
    // drag goes on there; back on the graph it is put back
    let interior = drag.index > 0 && drag.index < drag.start.nodes.count - 1
    if interior, !graph.insetBy(dx: -offGraph, dy: -offGraph).contains(target) {
      c.remove(drag.index)
      selected = nil
    } else {
      c.move(drag.index, to: point(target))
      selected = drag.index
    }
    if c != dragged {
      dragged = c
      change(c)
      needsDisplay = true
    }
  }

  override func mouseUp(with event: NSEvent) {
    guard let drag, isHeld else { return }
    let unmoved = drag.added && dragged == drag.start
    needsDisplay = true
    guard unmoved else { return letGo() }
    self.drag = nil
    dragged = nil
    let closing = DispatchWorkItem { [weak self] in self?.letGo() }
    added = (drag.index, closing)
    DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: closing)
  }

  override func keyDown(with event: NSEvent) {
    if [123, 124].contains(event.keyCode) {
      // with a point picked they are not for the photos. else past the list
      // the curve is in, which would swallow them (AppDelegate.takes)
      if selected == nil { window?.nextResponder?.keyDown(with: event) }
      return
    }
    let deleteKeys: Set<UInt16> = [51, 117]  // delete, forward delete
    guard deleteKeys.contains(event.keyCode), let i = selected, drag == nil else {
      super.keyDown(with: event)
      return
    }
    letGo()
    var c = curve
    if c.remove(i) { commit(c) }
    selected = nil
    needsDisplay = true
  }

  /// a change made in one go, one step of undo
  private func commit(_ c: Curve) {
    hold = press?()
    change(c)
    letGo()
  }

  /// the press is of the photo in the window: its curve, dragged on, was the
  /// next one's
  private var isHeld: Bool {
    if hold?.isOpen == true { return true }
    if drag != nil {
      letGo()
      needsDisplay = true
    }
    return false
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    let g = graph
    NSColor.quaternaryLabelColor.withAlphaComponent(0.08).setFill()
    NSBezierPath(roundedRect: g, xRadius: 3, yRadius: 3).fill()
    if let heights, let tint = histogram?.1.tint { fill(heights, tint) }

    // quarters, and the straight curve. the hairlines on the middle of a
    // device pixel: across two, each was drawn at half strength (1.65:1
    // where one pixel was 3:1)
    func crisp(_ v: CGFloat) -> CGFloat {
      // the view itself may sit between device pixels
      let b = convertToBacking(CGPoint(x: v, y: v))
      return convertFromBacking(CGPoint(x: floor(b.x) + 0.5, y: floor(b.y) + 0.5)).x
    }
    func crispY(_ v: CGFloat) -> CGFloat {
      let b = convertToBacking(CGPoint(x: v, y: v))
      return convertFromBacking(CGPoint(x: floor(b.x) + 0.5, y: floor(b.y) + 0.5)).y
    }
    let grid = NSBezierPath()
    for k in 1...3 {
      let f = CGFloat(k) / 4
      let x = crisp(g.minX + f * g.width), y = crispY(g.minY + f * g.height)
      grid.move(to: CGPoint(x: x, y: g.minY))
      grid.line(to: CGPoint(x: x, y: g.maxY))
      grid.move(to: CGPoint(x: g.minX, y: y))
      grid.line(to: CGPoint(x: g.maxX, y: y))
    }
    grid.lineWidth = 0.5
    // the graph's edge and quarters at 3:1 on the panel, as WCAG asks of
    // a control's boundary: the separator color was 1.1-1.5:1. drawn in
    // the inspector's vibrant appearance, which ReadableColors handles
    NSColor.readableTertiaryLabel.setStroke()
    grid.stroke()
    let edge = CGRect(x: crisp(g.minX), y: crispY(g.minY), width: crisp(g.maxX) - crisp(g.minX),
                      height: crispY(g.maxY) - crispY(g.minY))
    let frame = NSBezierPath(roundedRect: edge, xRadius: 3, yRadius: 3)
    frame.lineWidth = 0.5
    frame.stroke()
    let diagonal = NSBezierPath()
    diagonal.move(to: g.origin)
    diagonal.line(to: CGPoint(x: g.maxX, y: g.maxY))
    diagonal.lineWidth = 0.5
    diagonal.setLineDash([3, 3], count: 2, phase: 0)
    NSColor.readableTertiaryLabel.setStroke()
    diagonal.stroke()

    let resolution = min(1024, max(64, Int(g.width * (window?.backingScaleFactor ?? 2))))
    ctx.saveGState()
    ctx.clip(to: g)
    for other in others { line(other, resolution, NSColor.readableTertiaryLabel, 1) }
    let shown = dragged ?? curve
    line(shown, resolution, NSColor.labelColor, 1.5)
    ctx.restoreGState()

    for (i, node) in shown.nodes.enumerated() {
      let c = location(node)
      let dot = NSBezierPath(ovalIn: CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7))
      (i == selected ? NSColor.labelColor : NSColor.windowBackgroundColor).setFill()
      dot.fill()
      dot.lineWidth = 1.5
      NSColor.labelColor.setStroke()
      dot.stroke()
    }
  }

  /// the histogram as a filled shape, as darktable's graphs draw it
  /// (gui/draw.h dt_draw_histogram_8_linxlogy): bin k at k / 255 of the
  /// width, on the curve's own x axis, its height scaled to the graph's
  /// less darktable's 5 px headroom (rgbcurve.c:908, tonecurve.c:1527)
  private func fill(_ heights: [Double], _ tint: CurveHistogramShape.Tint) {
    let g = graph
    let top = max(0, g.height - 5)
    let path = NSBezierPath()
    path.move(to: CGPoint(x: g.minX, y: g.minY))
    for (k, h) in heights.enumerated() {
      path.line(to: CGPoint(x: g.minX + CGFloat(k) / CGFloat(heights.count - 1) * g.width,
                            y: g.minY + CGFloat(h) * top))
    }
    path.line(to: CGPoint(x: g.maxX, y: g.minY))
    path.close()
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect: g, xRadius: 3, yRadius: 3).addClip()
    NSColor.curveHistogram(tint).setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
  }

  private func line(_ c: Curve, _ resolution: Int, _ color: NSColor, _ width: CGFloat) {
    let s = c.samples(resolution)
    guard !s.isEmpty else { return }
    let path = NSBezierPath()
    for (i, y) in s.enumerated() {
      let p = location(CurvePoint(x: Double(i) / Double(resolution - 1), y: y))
      if i == 0 { path.move(to: p) } else { path.line(to: p) }
    }
    path.lineWidth = width
    path.lineJoinStyle = .round
    color.setStroke()
    path.stroke()
  }
}

extension NSColor {
  /// the histogram behind a curve, per appearance: the tint's color at
  /// the opacity that stands it off the panel by CurveHistogramShape.Tint
  /// .contrast. the panel is the one ReadableColors measures against
  static func curveHistogram(_ tint: CurveHistogramShape.Tint) -> NSColor {
    switch tint {
    case .neutral: histogramNeutral
    case .red: histogramRed
    case .green: histogramGreen
    case .blue: histogramBlue
    }
  }

  private static let histogramNeutral = histogramFill(.neutral)
  private static let histogramRed = histogramFill(.red)
  private static let histogramGreen = histogramFill(.green)
  private static let histogramBlue = histogramFill(.blue)

  private static func histogramFill(_ tint: CurveHistogramShape.Tint) -> NSColor {
    NSColor(name: nil) { appearance in
      let dark = [.darkAqua, .vibrantDark].contains(appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]))
      let panel = dark ? contrastBackgrounds.dark : contrastBackgrounds.light
      let c = tint.color(dark: dark)
      return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: tint.alpha(over: panel, dark: dark))
    }
  }
}
