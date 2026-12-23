import AppKit
import DarktableKit
import SwiftUI

/// the photo as it was before the edit, on the canvas in place of it. it
/// renders from a session of its own (EditSession.before()), so that the
/// edit is neither changed nor saved by it. made the first time it is asked
/// for, and kept while the photo is open: the next time it shows at once
@MainActor @Observable
final class BeforeAfter {
  /// it was asked for; the edit stays on the canvas until it is there
  private(set) var shown = false
  /// it is on the canvas
  private(set) var onCanvas = false

  /// the session, its render loop and its histogram. let go on a worker:
  /// closing waits for a pass
  final class Render: @unchecked Sendable {
    let session: EditSession
    fileprivate(set) var loop: RenderLoop?
    fileprivate(set) var live: LiveHistogram?

    fileprivate init(_ session: EditSession) { self.session = session }
    func stop() { loop?.stop() }
  }

  @ObservationIgnored private var render: Render?
  @ObservationIgnored private var making: Task<Void, Never>?
  @ObservationIgnored private weak var photo: EditSession?
  @ObservationIgnored private var lastGeneration: UInt64?
  /// the edit's frames, while the photo's are on the canvas, and the
  /// photo's while the edit's are
  @ObservationIgnored private var editFrames: [UploadedFrame] = []
  @ObservationIgnored private var frames: [UploadedFrame] = []
  /// the edit's geometry when the photo's frames were made
  @ObservationIgnored private var geometry: UInt64?

  func show(of session: EditSession, on view: MetalImageView, histogram: HistogramModel) {
    guard !shown else { return }
    shown = true
    photo = session
    editFrames = view.frames
    // cropped and turned as it was then
    if let last = editFrames.last, last.geometry == geometry, !frames.isEmpty {
      view.show(frames)
      onCanvas = true
    }
    geometry = editFrames.last?.geometry
    let kept = render, last = making
    let uploader = view.uploader
    making = Task { [weak self, weak view, weak histogram] in
      await last?.value
      let made = await Task.detached(priority: .userInitiated) { () -> Render? in
        guard let render = kept ?? session.before().map(Render.init) else { return nil }
        render.session.followGeometry(of: session)
        return render
      }.value
      guard let self, photo === session else {
        // another photo was opened meanwhile
        if kept == nil, let made { Task.detached { _ = made } }
        return
      }
      guard let made else { return failed() }
      if render == nil { render = made }
      guard let render, let view else { return }
      if render.loop == nil { start(render, uploader: uploader, view: view, histogram: histogram) }
      guard shown else { return }
      if let live = render.live, let histogram {
        histogram.follow(live)
        if onCanvas { for frame in view.frames { frame.count(in: live) } }
      }
      if let zoom = view.zoom {
        render.session.setViewport(width: Int(zoom.canvas.width), height: Int(zoom.canvas.height))
        render.session.setZoom(zoom.request)
      }
      if lastGeneration != render.session.generation { render.loop?.renderSharpNext() }
    }
  }

  private func failed() {
    shown = false
    onCanvas = false
  }

  private func start(_ render: Render, uploader: FrameUploader, view: MetalImageView, histogram: HistogramModel?) {
    let session = render.session
    let live = LiveHistogram(device: uploader.device) { live in
      HistogramWorker.shared.kick(session, overview: live, done: {})
    } show: { [weak histogram] live, reading in
      histogram?.show(reading, of: live)
    }
    render.live = live
    render.loop = RenderLoop(session: session) { [weak self, weak view] frame, _ in
      guard let uploaded = uploader.texture(for: frame) else { return }
      Task { @MainActor in
        guard let self, let view else { return }
        self.arrived(uploaded, of: session, live: live, on: view)
      }
    }
  }

  private func arrived(_ frame: UploadedFrame, of session: EditSession, live: LiveHistogram, on view: MetalImageView) {
    guard render?.session === session, shown else { return }
    frame.count(in: live)
    lastGeneration = frame.generation
    if !onCanvas { editFrames = view.frames }
    view.show(frame)
    onCanvas = true
  }

  /// the view changed while it is shown
  func kick(_ change: (EditSession) -> Void) {
    guard let render else { return }
    change(render.session)
    render.loop?.kick()
  }

  /// a frame of the edit, rendered as this was asked for: false if it
  /// belongs on the canvas
  func takes(edited frame: UploadedFrame) -> Bool {
    guard onCanvas else { return false }
    editFrames = frame.region.isWhole ? [frame] : editFrames.filter(\.region.isWhole) + [frame]
    return true
  }

  /// the edit's frames come back as they were; the canvas asks for new ones
  /// where it was moved since
  func end(on view: MetalImageView) {
    guard shown else { return }
    shown = false
    guard onCanvas else { return }
    onCanvas = false
    frames = view.frames
    view.show(editFrames)
    editFrames = []
  }

  /// the photo closes
  func close() -> Render? {
    defer {
      render = nil
      photo = nil
      shown = false
      onCanvas = false
      frames = []
      editFrames = []
      geometry = nil
      lastGeneration = nil
    }
    render?.stop()
    return render
  }

  /// it has rendered what the canvas shows
  var settled: Bool {
    guard onCanvas, let render, let lastGeneration else { return false }
    return lastGeneration >= render.session.generation
  }
}

/// over the photo while it is shown without its edit, as Lightroom says it
struct BeforeLabel: View {
  let before: BeforeAfter

  var body: some View {
    if before.onCanvas {
      Text("Before")
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(OverlayBackground(), in: .capsule)
        .environment(\.colorScheme, .dark)
        .padding(.top, 16)
        .allowsHitTesting(false)
    }
  }
}
