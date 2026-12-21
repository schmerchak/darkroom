import AppKit
import DarktableKit
import SwiftUI
import UniformTypeIdentifiers

/// the spike's app: open a raw, drag exposure, see it at display rate
@main
struct DarkroomApp: App {
  var body: some Scene {
    WindowGroup {
      ContentView()
    }

    .windowToolbarStyle(.unified)
  }
}

enum Paths {
  // the spike runs from the source tree: the engine's data and plugins are
  // in darktable's build directory
  static let repo = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  static let support: URL = {
    let url = URL.applicationSupportDirectory.appending(path: "DarktableApple")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }()
}

@MainActor
let engine: Engine? = try? Engine(root: Paths.repo.appending(path: "build").path,
                                  configDirectory: Paths.support.path,
                                  library: Paths.support.appending(path: "library.db").path)

@MainActor @Observable
final class EditorModel {
  var exposure: Float = 0
  var exposureRange: ClosedRange<Float> = -3...4
  var title = "No image"
  var renderTime: Duration?
  var latency: Duration?
  var error: String?

  private var loadingValues = false
  private(set) var framesPresented = 0
  private(set) var latencies: [Duration] = []
  // per pass: render in the engine, texture upload, wait for the main thread
  private(set) var passTimes: [(render: Duration, upload: Duration, hop: Duration)] = []
  private var session: EditSession?
  private var loop: RenderLoop?
  private weak var view: MetalImageView?
  // when each queued generation was asked for, to measure edit-to-photon
  private var edits: [(generation: UInt64, at: ContinuousClock.Instant)] = []

  func attach(_ view: MetalImageView) {
    self.view = view
    view.onPixelSize = { [weak self] size in
      self?.session?.setViewport(width: Int(size.width), height: Int(size.height))
      self?.loop?.kick()
    }
    view.onPresented = { [weak self] generation in self?.presented(generation) }
  }

  func open(_ url: URL) {
    guard let engine else { error = "darktable failed to start"; return }
    guard let session = engine.open(path: url.path) else {
      error = "could not open \(url.lastPathComponent)"
      return
    }
    error = nil
    title = url.lastPathComponent
    loop?.stop()
    self.session = session
    edits = []
    latency = nil
    // reading the image's value must not queue it back as an edit
    loadingValues = true
    exposure = session.get(op: "exposure", field: "exposure") ?? 0
    loadingValues = false
    if let view {
      let size = view.bounds.size, scale = view.window?.backingScaleFactor ?? 2
      session.setViewport(width: Int(size.width * scale), height: Int(size.height * scale))
    }
    guard let uploader = view?.uploader else { return }
    loop = RenderLoop(session: session) { [weak self] frame, took in
      let clock = ContinuousClock()
      let start = clock.now
      guard let uploaded = uploader.texture(for: frame) else { return }
      let uploaded_at = clock.now
      Task { @MainActor in
        self?.view?.show(uploaded)
        self?.renderTime = took
        self?.passTimes.append((took, uploaded_at - start, clock.now - uploaded_at))
      }
    }
    loop?.kick()
  }

  func setExposure(_ value: Float) {
    guard let session, !loadingValues else { return }
    session.set(op: "exposure", field: "exposure", value: value)
    edits.append((session.generation, .now))
    loop?.kick()
  }

  var hasImage: Bool { view?.hasTexture ?? false }

  /// sweep exposure from the main thread at 120 Hz, as a fast drag would,
  /// and report latency, image updates and main thread stalls
  func benchmark(seconds: Double = 4) async -> String {
    while !hasImage { try? await Task.sleep(for: .milliseconds(50)) }
    try? await Task.sleep(for: .milliseconds(500))
    latencies = []
    passTimes = []
    framesPresented = 0
    let clock = ContinuousClock()
    let ticks = Int(seconds * 120)
    var worstTick = Duration.zero
    var lateTicks = 0
    var last = clock.now
    let start = clock.now
    for i in 0..<ticks {
      let phase = Double(i) / Double(ticks) * 2 * .pi * 2
      exposure = Float(0.7 + 1.5 * sin(phase))
      setExposure(exposure)
      try? await Task.sleep(until: start + .microseconds(8333 * (i + 1)), clock: clock)
      let now = clock.now
      worstTick = max(worstTick, now - last)
      if now - last > .microseconds(12500) { lateTicks += 1 }
      last = now
    }
    try? await Task.sleep(for: .milliseconds(500))
    let sorted = latencies.sorted()
    func mean(_ d: [Duration]) -> String { d.isEmpty ? "-" : ms(d.reduce(.zero, +) / d.count) }
    func pct(_ p: Double) -> String { sorted.isEmpty ? "-" : ms(sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]) }
    return """
      sweep \(ticks) edits over \(seconds)s at 120 Hz
      image updates on screen: \(framesPresented) (\(String(format: "%.1f", Double(framesPresented) / seconds)) per second)
      edit->screen latency p50 \(pct(0.5)) p90 \(pct(0.9)) max \(pct(0.999))
      worst main-thread tick \(ms(worstTick)) (8.3 ms is on time), \(lateTicks) of \(ticks) ticks over 12.5 ms
      per pass mean: render \(mean(passTimes.map(\.render))) upload \(mean(passTimes.map(\.upload))) main-thread hop \(mean(passTimes.map(\.hop)))
      viewport \(view.map { "\(Int($0.bounds.width))x\(Int($0.bounds.height)) pt" } ?? "-")
      """
  }

  private func presented(_ generation: UInt64) {
    guard let last = edits.last(where: { $0.generation <= generation }) else { return }
    latency = .now - last.at
    latencies.append(.now - last.at)
    framesPresented += 1
    edits.removeAll { $0.generation <= generation }
  }
}

struct ContentView: View {
  @State private var model = EditorModel()
  @State private var importing = false

  var body: some View {
    ImageView(model: model)
      .overlay(alignment: .topLeading) { stats }
      .inspector(isPresented: .constant(true)) {
        Form {
          Section("Exposure") {
            LabeledContent("Exposure") {
              Text(model.exposure, format: .number.precision(.fractionLength(2)))
                .monospacedDigit()
            }
            Slider(value: $model.exposure, in: model.exposureRange)
              .onChange(of: model.exposure) { _, value in model.setExposure(value) }
          }
        }
        .formStyle(.grouped)
        .inspectorColumnWidth(min: 240, ideal: 280)
      }
      .navigationTitle(model.title)
      .toolbar {
        Button("Open", systemImage: "folder") { importing = true }
      }
      .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .rawImage]) { result in
        if case .success(let url) = result { model.open(url) }
      }
      .dropDestination(for: URL.self) { urls, _ in
        guard let url = urls.first else { return false }
        model.open(url)
        return true
      }
      .onAppear {
        // run.sh passes an image to open this way: a path given to `open`
        // as a document stops SwiftUI from opening its window
        if let path = ProcessInfo.processInfo.environment["DARKROOM_OPEN"] {
          model.open(URL(filePath: path))
        }
        if let out = ProcessInfo.processInfo.environment["DARKROOM_BENCH"] {
          Task {
            let report = await model.benchmark()
            try? report.write(toFile: out, atomically: true, encoding: .utf8)
          }
        }
      }
  }

  private var stats: some View {
    VStack(alignment: .leading, spacing: 2) {
      if let error = model.error { Text(error).foregroundStyle(.red) }
      if let t = model.renderTime { Text("render \(ms(t))") }
      if let l = model.latency { Text("edit→screen \(ms(l))") }
    }
    .font(.caption.monospacedDigit())
    .padding(8)
    .background(.regularMaterial, in: .rect(cornerRadius: 8))
    .padding()
  }

  private func ms(_ d: Duration) -> String { Darkroom.ms(d) }
}

func ms(_ d: Duration) -> String {
  String(format: "%.1f ms", Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)
}

