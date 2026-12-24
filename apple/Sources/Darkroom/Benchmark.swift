import AppKit
import DarktableKit

/// what is recorded while a benchmark runs
@MainActor final class Measurements {
  /// per pass that arrived: render in the engine, texture upload, wait for
  /// the main thread
  var passes: [(region: FrameRegion, render: Duration, upload: Duration, hop: Duration)] = []
  /// from an edit to the display
  var latencies: [Duration] = []
}

/// the benchmarks (bench.sh), and the gestures they and test scripts play
extension EditorModel {
  /// the canvas size every benchmark runs at. render time follows the
  /// pixel count, and the window's size is whatever the user left it at:
  /// a 1176x881 pt canvas took 59 ms edit-to-screen where a small window
  /// had taken 24 ms, so runs at different sizes cannot be compared
  static let benchViewport = CGSize(width: 900, height: 600)

  /// how a benchmark runs: from the environment bench.sh sets, or from an
  /// automation command
  struct BenchOptions {
    /// "zoom": a pinch and pan gesture sweep; "curve": a tone curve point
    /// dragged; otherwise exposure
    var mode = ""
    /// full screen instead of the pinned benchViewport
    var fullScreen = false
    /// spektrafilm on, on its default film
    var film = false
    /// at 100%, about the center
    var actualSize = false
    /// "<op>.<field>": that setting dragged across its slider's span
    /// instead of exposure, on the op's last instance
    var drag = ""

    static var environment: BenchOptions {
      let env = ProcessInfo.processInfo.environment
      return BenchOptions(mode: env["DARKROOM_BENCH_MODE"] ?? "", fullScreen: env["DARKROOM_BENCH_WINDOW"] == "full",
                          film: env["DARKROOM_BENCH_FILM"] == "1", actualSize: env["DARKROOM_BENCH_ZOOM"] == "actual",
                          drag: env["DARKROOM_BENCH_DRAG"] ?? "")
    }
  }

  /// the one `options` asks for
  func runBenchmark(_ options: BenchOptions = .environment) async -> String {
    switch options.mode {
    case "zoom": await benchmarkZoom(options)
    case "settle": await benchmarkSettle(options)
    default: await benchmarkEdits(options)
    }
  }

  /// sweep exposure from the main thread at 120 Hz, as a fast drag would,
  /// and report latency, image updates and main thread stalls
  private func benchmarkEdits(seconds: Double = 4, _ options: BenchOptions) async -> String {
    let setup = await prepareBenchmark(options)
    let memoryBefore = memoryReport()
    let measured = Measurements()
    measurements = measured
    defer { measurements = nil }
    let presentedBefore = framesPresented, arrivedBefore = framesArrived
    let clock = ContinuousClock()
    let ticks = Int(seconds * 120)
    let exposure = firstInstance(of: "exposure")
    let ev = exposure?.field(named: "exposure")
    // DARKROOM_BENCH_MODE=curve: a point of tone curve's curve dragged up
    // and down instead, as the curve graph sends it
    let tone = options.mode == "curve" ? firstInstance(of: "tonecurve") : nil
    let layout = CurveLayout.tonecurve
    // DARKROOM_BENCH_DRAG=<op>.<field>: that setting swept over the middle
    // of its slider's span, about its center
    let dragged: (module: ModuleState, field: FieldState, center: Double, amplitude: Double)? = {
      let parts = options.drag.split(separator: ".", maxSplits: 1).map(String.init)
      guard parts.count == 2, let module = modules.last(where: { $0.info.op == parts[0] }),
            let field = module.field(named: parts[1]),
            let range = SliderRange.of(field.info, op: module.info.op, display: nil)?.everyday else { return nil }
      return (module, field, (range.lowerBound + range.upperBound) / 2, (range.upperBound - range.lowerBound) * 0.4)
    }()
    let start = clock.now
    // as a slider drag is: one step of undo
    dragging(true)
    let slid = tone != nil ? nil : dragged?.field ?? ev
    slid?.slidFrom = slid?.value
    defer {
      slid?.slidFrom = nil
      dragging(false)
    }
    let timing = await gesture(events: ticks) { _, i in
      let phase = Double(i) / Double(ticks) * 2 * .pi * 2
      if let tone {
        let value = { (name: String) in tone.field(named: name)?.value }
        var curve = layout.curve(0, value)
        let y = 0.5 + 0.2 * sin(phase)
        if let k = curve.nodes.firstIndex(where: { abs($0.x - 0.5) < 1e-6 }) {
          curve.move(k, to: CurvePoint(x: 0.5, y: y))
        } else {
          _ = curve.insert(CurvePoint(x: 0.5, y: y))
        }
        let values = layout.changes(0, to: curve, value)
        if !values.isEmpty { set(tone, values, action: tone.title) }
      } else if let dragged {
        set(dragged.module, dragged.field, value: dragged.center + dragged.amplitude * sin(phase))
      } else if let exposure, let ev { set(exposure, ev, value: 0.7 + 1.5 * sin(phase)) }
    }
    let elapsed = (clock.now - start) / .seconds(1)
    let arrived = framesArrived - arrivedBefore
    // the full-resolution frame that follows the drag's drafts
    let ended = clock.now
    var settled: Duration?
    while clock.now - ended < .seconds(3) {
      if view?.showsFullResolution == true { settled = clock.now - ended; break }
      try? await Task.sleep(for: .milliseconds(5))
    }
    try? await Task.sleep(for: .milliseconds(500))
    let presented = framesPresented - presentedBefore
    let sorted = measured.latencies.sorted(), passes = measured.passes
    func mean(_ d: [Duration]) -> String { d.isEmpty ? "-" : ms(d.reduce(.zero, +) / d.count) }
    func pct(_ p: Double) -> String { sorted.isEmpty ? "-" : ms(sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]) }
    return """
      sweep \(ticks) \(tone != nil ? "tone curve" : dragged != nil ? options.drag : "exposure") edits at 120 Hz, planned \(seconds)s, took \(String(format: "%.2f", elapsed))s
      image updates on screen: \(presented) (\(String(format: "%.1f", Double(presented) / elapsed)) per second)
      frames from the engine: \(arrived) (\(String(format: "%.1f", Double(arrived) / elapsed)) per second)
      edit->screen latency p50 \(pct(0.5)) p90 \(pct(0.9)) max \(pct(0.999))
      \(timing.ticks)
      \(launch.report)
      per pass mean: render \(mean(passes.map(\.render))) upload \(mean(passes.map(\.upload))) main-thread hop \(mean(passes.map(\.hop)))
      viewport \(view.map { "\(Int($0.bounds.width))x\(Int($0.bounds.height)) pt" } ?? "-")\(setup)
      window \(windowReport)
      full resolution on screen \(settled.map(ms) ?? "never") after the last edit: \(view?.shownFrame ?? "-")
      memory before the sweep: \(memoryBefore)
      memory after: \(memoryReport())
      """
  }

  /// whether the window could be seen during the run, and whether the app
  /// was the active one: a covered window presents nothing
  private var windowReport: String {
    guard let window = view?.window else { return "-" }
    return "\(window.occlusionState.contains(.visible) ? "visible" : "occluded"), app \(NSApp.isActive ? "active" : "in the background")"
  }

  /// the process's resident size and footprint, and what the session's
  /// pipe caches hold, in MB
  func memoryReport() -> String {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    func mb(_ bytes: UInt64) -> String { "\(bytes / 1_000_000) MB" }
    let process = result == KERN_SUCCESS
      ? "RSS \(mb(info.resident_size)), footprint \(mb(info.phys_footprint))" : "RSS -"
    let cache = cacheBytes.map { ", pipe cache full \(mb($0.full)) draft \(mb($0.draft))" } ?? ""
    return process + cache
  }

  /// wait for steady state (an image on screen, OpenCL started), then set
  /// the canvas up as the environment asks:
  /// - DARKROOM_BENCH_WINDOW=full: a full-screen window instead of the
  ///   pinned benchViewport
  /// - DARKROOM_BENCH_FILM=1: spektrafilm on, on its default film
  /// - DARKROOM_BENCH_ZOOM=actual: at 100%, about the center
  /// returns what was set up, for the report
  private func prepareBenchmark(_ options: BenchOptions) async -> String {
    while !hasImage || gpu == nil { try? await Task.sleep(for: .milliseconds(50)) }
    var setup = ""
    if options.fullScreen, let window = view?.window {
      // not restored at the next launch, which would start full screen
      window.isRestorable = false
      window.setFrameAutosaveName("")
      if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
      for _ in 0..<100 where !window.styleMask.contains(.fullScreen) {
        try? await Task.sleep(for: .milliseconds(50))
      }
      setup += ", full screen"
    } else {
      pinViewport(Self.benchViewport)
    }
    if options.film, let film = firstInstance(of: ViewTransforms.film) {
      setEnabled(film, true)
      setup += ", spektrafilm on"
    }
    if options.actualSize {
      actualSize()
      setup += ", zoomed to 100%"
    }
    // settle, and let the changes render their frames
    try? await Task.sleep(for: .seconds(3))
    return setup
  }

  /// pinch in, pan around and pinch out at 120 Hz from the main thread, as
  /// a trackpad gesture does, and report how the main thread kept up and
  /// how many renders of the new view arrived meanwhile
  private func benchmarkZoom(seconds: Double = 4, _ options: BenchOptions) async -> String {
    let setup = await prepareBenchmark(options)
    guard let view else { return "no view" }
    let ticks = Int(seconds * 120)
    let shown = (view.framesShown, view.regionsShown)
    let size = view.bounds.size, scale = view.window?.backingScaleFactor ?? 2
    let point = CGPoint(x: size.width * scale * 0.3, y: size.height * scale * 0.6)
    let zoomTicks = 0.25 * Double(ticks)
    let start = ContinuousClock.now
    let timing = await gesture(events: ticks) { view, i in
      switch Double(i) / Double(ticks) {
      // fit to about 100% and back, panning in circles between
      case ..<0.25: view.zoom(by: pow(1 / 0.15, 1 / zoomTicks), about: point)
      case ..<0.75:
        let a = Double(i) / 30
        view.pan(by: CGVector(dx: 40 * cos(a), dy: 40 * sin(a)))
      default: view.zoom(by: pow(0.15, 1 / zoomTicks), about: point)
      }
    }
    let elapsed = (ContinuousClock.now - start) / .seconds(1)
    return """
      gesture \(ticks) events at 120 Hz (pinch in, pan, pinch out), took \(String(format: "%.2f", elapsed))s
      frames from the engine meanwhile: \(view.framesShown - shown.0), zoomed regions among them \(view.regionsShown - shown.1)
      per event on the main thread: mean \(ms(timing.work / ticks)) worst \(ms(timing.worstWork))
      \(timing.ticks)
      viewport \(Int(view.bounds.width))x\(Int(view.bounds.height)) pt\(setup)
      window \(windowReport)
      worst nextDrawable wait \(ms(MetalImageView.worstDrawableWait))
      """
  }

  /// how a gesture's events kept time on the main thread
  struct GestureTiming {
    var events = 0, lateTicks = 0
    var worstTick = Duration.zero, work = Duration.zero, worstWork = Duration.zero
    /// when the last event was handled
    var ended = ContinuousClock.now

    var ticks: String {
      "worst main-thread tick \(ms(worstTick)) (8.3 ms is on time), \(lateTicks) of \(events) ticks over 12.5 ms"
    }
    var summary: String {
      "\(lateTicks) of \(events) ticks over 12.5 ms, worst tick \(ms(worstTick)), per event mean \(ms(work / max(events, 1))) worst \(ms(worstWork))"
    }
  }

  /// `events` gesture events at 120 Hz from the main thread, each handled
  /// by `step` as the canvas's pinch and scroll handlers do
  func gesture(events: Int, _ step: (MetalImageView, Int) -> Void) async -> GestureTiming {
    var t = GestureTiming(events: events)
    guard let view else { return t }
    let clock = ContinuousClock()
    let start = clock.now
    var last = start
    for i in 0..<events {
      let t0 = clock.now
      step(view, i)
      let work = clock.now - t0
      t.work += work
      t.worstWork = max(t.worstWork, work)
      t.ended = clock.now
      try? await Task.sleep(until: start + .microseconds(8333 * (i + 1)), clock: clock)
      let now = clock.now
      t.worstTick = max(t.worstTick, now - last)
      if now - last > .microseconds(12500) { t.lateTicks += 1 }
      last = now
    }
    return t
  }

  /// a drag of the crop box in crop mode, as the mouse's would be: pressed
  /// on what `grab` names (the middle, an edge's middle or a corner),
  /// swung back and forth by up to `by` canvas points along a sine, ending
  /// out at `by`, then released. nil when the box is not on the canvas
  func cropDrag(_ grab: CropBox.Grab, by: CGVector, events: Int, shift: Bool, option: Bool,
                hold: Double = 0) async -> GestureTiming? {
    guard let view, let zoom = view.zoom, let box = view.cropBox else { return nil }
    // .move holds every edge: pressed in the middle, not at a corner
    let edge = grab == .move ? [] : grab
    let x = edge.contains(.left) ? box.minX : edge.contains(.right) ? box.maxX : box.midX
    let y = edge.contains(.top) ? box.minY : edge.contains(.bottom) ? box.maxY : box.midY
    let start = zoom.canvasPoint(CGPoint(x: x, y: y))
    let px = view.window?.backingScaleFactor ?? 2
    guard view.beginCropDrag(at: start) else { return nil }
    let timing = await gesture(events: events) { view, i in
      let swing = sin(Double.pi * 2.5 * Double(i + 1) / Double(events))
      view.moveCropDrag(to: CGPoint(x: start.x + by.dx * px * swing, y: start.y + by.dy * px * swing),
                        shift: shift, option: option)
    }
    // held where it ended, as a hand would at the canvas's edge
    if hold > 0 { try? await Task.sleep(for: .seconds(hold)) }
    view.endCropDrag()
    return timing
  }

  /// the Angle slider dragged as a person drags it: held, swung at 120 Hz
  /// along a sine up to `to` degrees and back, ending at `to`, let go
  func angleDrag(to angle: Double, events: Int) async -> GestureTiming? {
    guard cropping, angleGeometry() != nil else { return nil }
    let from = cropAngle
    let hold = controls.hold()
    defer { hold.end() }
    angleDragging(true)
    let timing = await gesture(events: events) { [self] _, i in
      let swing = sin(Double.pi * 2.5 * Double(i + 1) / Double(events))
      setCropAngle(from + (angle - from) * swing)
    }
    angleDragging(false)
    return timing
  }

  /// the straighten tool's line drawn from one canvas point to another
  func straightenLine(from a: CGPoint, to b: CGPoint) -> Bool {
    guard cropping, let view, angleGeometry() != nil else { return false }
    view.drawStraighten(from: a, to: b)
    return true
  }

  /// the same line drawn with mouse events sent to the window, as AppKit
  /// delivers a press, `steps` drags and a release: through the canvas's
  /// own mouse handling, without the screen's pointer. with the app in
  /// the background AppKit passes on a press with Command only (the click
  /// that would activate it otherwise does nothing)
  func straightenByMouse(from a: CGPoint, to b: CGPoint, steps: Int, command: Bool) -> Bool {
    guard cropping, let view, let window = view.window, angleGeometry() != nil else { return false }
    let scale = window.backingScaleFactor
    func location(_ p: CGPoint) -> NSPoint { view.convert(NSPoint(x: p.x / scale, y: p.y / scale), to: nil) }
    func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent? {
      NSEvent.mouseEvent(with: type, location: location(p), modifierFlags: command ? .command : [],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                         context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
    }
    guard let down = event(.leftMouseDown, a) else { return false }
    window.sendEvent(down)
    for i in 1...max(1, steps) {
      let t = Double(i) / Double(max(1, steps))
      if let drag = event(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) {
        window.sendEvent(drag)
      }
    }
    if let up = event(.leftMouseUp, b) { window.sendEvent(up) }
    return true
  }

  /// a pinch about the canvas's center that ends at exactly `scale`
  func pinch(to scale: Double, events: Int) async -> GestureTiming {
    guard let view, let from = view.zoom?.scale, let canvas = view.zoom?.canvas else { return GestureTiming() }
    let point = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
    let factor = pow(scale / from, 1 / Double(events))
    return await gesture(events: events) { view, i in
      view.zoom(by: i == events - 1 ? scale / (view.zoom?.scale ?? scale) : factor, about: point)
    }
  }

  /// how long until every change has rendered and the canvas shows the
  /// full-resolution frame
  private func untilSettled(from start: ContinuousClock.Instant, limit: Duration = .seconds(5)) async -> Duration? {
    let clock = ContinuousClock()
    while clock.now - start < limit {
      if settled { return clock.now - start }
      try? await Task.sleep(for: .milliseconds(2))
    }
    return nil
  }

  /// zoom to 100% and pan there as gestures do, editing after each, and
  /// report how long each waits for the full-resolution frame and how big
  /// the regions the engine rendered were (bench mode "settle")
  private func benchmarkSettle(rounds: Int = 3, _ options: BenchOptions) async -> String {
    var setup = await prepareBenchmark(options)
    guard let view, let exposure = firstInstance(of: "exposure"),
          let ev = exposure.field(named: "exposure"),
          let canvas = view.zoom?.canvas else { return "no image, or no exposure module" }
    setup += ", canvas \(Int(canvas.width))x\(Int(canvas.height)) px"
    let clock = ContinuousClock()
    var lines: [String] = []
    let measured = Measurements()
    measurements = measured
    defer { measurements = nil }
    // the frames a phase brought: drafts, then the full-resolution one
    func frames() -> String {
      defer { measured.passes = [] }
      guard !measured.passes.isEmpty else { return "no frames" }
      var groups: [(String, [Duration])] = []
      for pass in measured.passes {
        let r = pass.region, d = pass.render
        let key = "\(r.width)x\(r.height)@\(String(format: "%.2f", r.scale))"
        if let i = groups.firstIndex(where: { $0.0 == key }) { groups[i].1.append(d) } else { groups.append((key, [d])) }
      }
      return groups.map { key, d in
        "\(d.count)x \(key) render \(d.count == 1 ? ms(d[0]) : "\(ms(d.min()!))-\(ms(d.max()!))")"
      }.joined(separator: "; ")
    }
    func t(_ d: Duration?) -> String { d.map(ms) ?? "never" }
    for round in 1...rounds {
      zoomToFit()
      _ = await untilSettled(from: clock.now)
      try? await Task.sleep(for: .milliseconds(300))
      measured.passes = []

      let zoom = await pinch(to: 1, events: 60)
      let zoomSettle = await untilSettled(from: zoom.ended)
      try? await Task.sleep(for: .milliseconds(300))
      let zoomFrames = frames()

      var start = clock.now
      set(exposure, ev, value: ev.value + 0.1)
      let editAfterZoom = await untilSettled(from: start)
      try? await Task.sleep(for: .milliseconds(300))
      let editAfterZoomFrames = frames()

      // to one side and down, a third and a sixth of the canvas
      let sign: Double = round % 2 == 0 ? -1 : 1
      let step = CGVector(dx: sign * canvas.width / 3 / 60, dy: canvas.height / 6 / 60)
      let pan = await gesture(events: 60) { view, _ in view.pan(by: step) }
      let panSettle = await untilSettled(from: pan.ended)
      try? await Task.sleep(for: .milliseconds(300))
      let panFrames = frames()

      start = clock.now
      set(exposure, ev, value: ev.value - 0.1)
      let editAfterPan = await untilSettled(from: start)
      try? await Task.sleep(for: .milliseconds(300))
      let editAfterPanFrames = frames()

      start = clock.now
      set(exposure, ev, value: ev.value + 0.05)
      let secondEdit = await untilSettled(from: start)
      try? await Task.sleep(for: .milliseconds(300))
      let secondEditFrames = frames()

      lines.append("""
        round \(round):
          pinch fit->100%: \(zoom.summary)
            full resolution \(t(zoomSettle)) after its last event; frames: \(zoomFrames)
          edit after the zoom: full resolution \(t(editAfterZoom)) after it; frames: \(editAfterZoomFrames)
          pan at 100%: \(pan.summary)
            full resolution \(t(panSettle)) after its last event; frames: \(panFrames)
          edit after the pan: full resolution \(t(editAfterPan)) after it; frames: \(editAfterPanFrames)
          another edit: full resolution \(t(secondEdit)) after it; frames: \(secondEditFrames)
        """)
    }
    zoomToFit()
    return """
      settle: \(rounds) rounds of pinch to 100% (60 events at 120 Hz), edit, pan (60 events), edit, edit
      viewport \(Int(view.bounds.width))x\(Int(view.bounds.height)) pt\(setup)
      window \(windowReport)
      \(lines.joined(separator: "\n"))
      memory after: \(memoryReport())
      """
  }

  /// resizes the window so the canvas is `size`, without saving that as
  /// the window's frame: a benchmark should not leave the user's window
  /// small
  func pinViewport(_ size: CGSize) {
    guard let view, let window = view.window else { return }
    window.setFrameAutosaveName("")
    var content = window.contentRect(forFrameRect: window.frame).size
    content.width += size.width - view.bounds.width
    content.height += size.height - view.bounds.height
    window.setContentSize(content)
  }
}
