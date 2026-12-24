import AppKit
import DarktableKit
import SwiftUI

/// the photo as it was before the edit, on the canvas in place of it. it
/// renders from a session of its own (EditSession.before()), so that the
/// edit is neither changed nor saved by it. made the first time it is asked
/// for, and kept while the photo is open: the next time it shows at once
@MainActor @Observable
final class BeforeAfter {
  private var state = none
  private static var none: BeforeFrames<UploadedFrame> { BeforeFrames { $0.region.isWhole } }
  var shown: Bool { state.shown }
  var onCanvas: Bool { state.onCanvas }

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

  func show(of session: EditSession, on view: MetalImageView, histogram: HistogramModel) {
    guard !shown else { return }
    photo = session
    if let frames = state.show(over: view.frames, geometry: view.frames.last?.geometry) { view.show(frames) }
    let last = making
    let uploader = view.uploader
    making = Task { [weak self, weak view, weak histogram] in
      // pressed again meanwhile: it is made once
      await last?.value
      guard let self, photo === session, shown else { return }
      let kept = render
      let made = await Task.detached(priority: .userInitiated) { () -> Render? in
        guard let render = kept ?? session.before().map(Render.init) else { return nil }
        render.session.followGeometry(of: session)
        return render
      }.value
      guard photo === session else {
        // another photo was opened meanwhile. let go on a worker, and not
        // before the main actor has
        if kept == nil, let made {
          Task.detached {
            await MainActor.run {}
            _ = made
          }
        }
        return
      }
      guard let made else { return state.failed() }
      render = made
      guard let view else { return }
      if made.loop == nil { start(made, uploader: uploader, view: view, histogram: histogram) }
      guard shown else { return }
      if let zoom = view.zoom {
        made.session.setViewport(width: Int(zoom.canvas.width), height: Int(zoom.canvas.height))
        made.session.setZoom(zoom.request)
      }
      let next = state.ready(at: made.session.generation, edit: view.frames)
      if case .show(let frames) = next { view.show(frames) }
      if let live = made.live, let histogram {
        histogram.follow(live)
        if onCanvas { for frame in view.frames { frame.count(in: live) } }
      }
      if case .render = next { made.loop?.renderSharpNext() }
    }
  }

  private func start(_ render: Render, uploader: FrameUploader, view: MetalImageView, histogram: HistogramModel?) {
    let session = render.session
    // shown until another is, it does not keep the photo open
    let live = LiveHistogram(device: uploader.device) { [weak session] live in
      if let session { HistogramWorker.shared.kick(session, overview: live, done: {}) }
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
    guard render?.session === session, state.arrived(frame, generation: frame.generation, edit: view.frames) else { return }
    frame.count(in: live)
    view.show(frame)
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
    state.takes(edited: frame)
  }

  /// the edit's frames come back as they were; the canvas asks for new ones
  /// where it was moved since
  func end(on view: MetalImageView) {
    if let edit = state.end(view.frames) { view.show(edit) }
  }

  /// the photo closes
  func close() -> Render? {
    defer {
      render = nil
      photo = nil
      state = Self.none
    }
    render?.stop()
    return render
  }

  /// it has rendered what the canvas shows
  var settled: Bool {
    guard let render else { return false }
    return state.hasRendered(render.session.generation)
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
        .overlayPanel(in: .capsule)
        .padding(.top, 16)
        .allowsHitTesting(false)
    }
  }
}
