import CoreGraphics
import Foundation
import Metal

/// keeps the histogram of an image open for editing up to date with the
/// frames the canvas is given, while something shows it: otherwise it
/// counts nothing. it always describes the whole image. a frame at fit is
/// that already, drafts included; zoomed in, a frame of an edit it has not
/// counted yet makes it ask for a small render of the whole image. the
/// render thread only leaves it a texture: the counting and the shape are
/// made on a queue of its own, and the main actor is handed the outcome
public final class LiveHistogram: @unchecked Sendable {
  public struct Reading: Sendable {
    public let histogram: PhotoHistogram
    public let drawing: HistogramDrawing
    /// where the photo clips. zoomed in, also where the region on the
    /// canvas does: the small render can lose a speck that is marked there
    public let clipping: ClippingEnds
  }

  /// no more often than this: more would not be seen, and costs the main
  /// thread
  static let interval = 1.0 / 60

  private typealias Counted = (texture: MTLTexture, edit: UInt64)
  private struct Waiting {
    var active = false
    var size = CGSize.zero
    /// the latest frames not counted yet
    var whole: Counted?, region: Counted?
    /// the canvas shows a region
    var zoomed = false
    /// the edit the latest frame of the whole image shows, and the one a
    /// render of it was asked for
    var wholeEdit: UInt64?, requested: UInt64?
    var resized = false
    var scheduled = false
    /// on its way to the main actor
    var reading: Reading?
    var counted = 0
  }
  private let lock = NSLock()
  private var waiting = Waiting()

  private let queue = DispatchQueue(label: "photo histogram", qos: .userInitiated)
  // the queue's
  private var binner: HistogramBinner?
  private var held: PhotoHistogram?
  private var regionClipping: ClippingEnds = []
  private var started: DispatchTime?

  private let device: MTLDevice
  private let requestOverview: @Sendable (LiveHistogram) -> Void
  private let show: @MainActor (LiveHistogram, Reading) -> Void

  /// `requestOverview`: render the whole image, small, on a worker, and
  /// hand it to overview(_:)
  public init(device: MTLDevice, requestOverview: @escaping @Sendable (LiveHistogram) -> Void,
              show: @escaping @MainActor (LiveHistogram, Reading) -> Void) {
    self.device = device
    self.requestOverview = requestOverview
    self.show = show
  }

  /// frames counted so far
  public var counted: Int { lock.withLock { waiting.counted } }
  /// nothing waits to be counted or shown
  public var isIdle: Bool {
    lock.withLock { !waiting.scheduled && waiting.reading == nil && waiting.requested == nil }
  }

  /// it is shown from now on, or no longer. the frames on the canvas come
  /// with it (frame(_:)): none may follow until the next edit
  public func setActive(_ active: Bool) {
    lock.withLock {
      guard waiting.active != active else { return }
      waiting.active = active
      waiting.whole = nil
      waiting.region = nil
      waiting.requested = nil
      if !active { waiting.reading = nil }
    }
  }

  /// the size it is drawn at, in points
  public func setSize(_ size: CGSize) {
    lock.withLock {
      guard waiting.size != size else { return }
      waiting.size = size
      waiting.resized = true
      schedule()
    }
  }

  /// a frame the canvas is given; `whole`: of the whole image. any thread
  public func frame(_ texture: MTLTexture, edit: UInt64, whole: Bool) {
    let ask = lock.withLock { () -> Bool in
      guard waiting.active else { return false }
      waiting.zoomed = !whole
      if whole {
        waiting.whole = (texture, edit)
        waiting.wholeEdit = edit
        waiting.region = nil
        waiting.requested = nil
      } else {
        waiting.region = (texture, edit)
      }
      schedule()
      guard !whole, waiting.wholeEdit != edit, waiting.requested != edit else { return false }
      waiting.requested = edit
      return true
    }
    if ask { requestOverview(self) }
  }

  /// the render asked for; nil if there was none to make
  public func overview(_ frame: Frame?) {
    let texture = frame.flatMap { HistogramBinner.texture(of: $0, on: device) }
    lock.withLock {
      waiting.requested = nil
      // back at fit meanwhile: the canvas's own frames are better
      guard waiting.active, waiting.zoomed, let frame, let texture else { return }
      waiting.whole = (texture, frame.edit)
      waiting.wholeEdit = frame.edit
      schedule()
    }
  }

  /// whether an overview is still of use, before it is rendered
  public var wantsOverview: Bool { lock.withLock { waiting.active && waiting.requested != nil } }

  // the lock held
  private func schedule() {
    guard !waiting.scheduled else { return }
    waiting.scheduled = true
    queue.async { [weak self] in self?.count() }
  }

  /// on the queue: counts what waits, the latest only
  private func count() {
    if let due = started.map({ $0 + Self.interval }), DispatchTime.now() < due {
      return queue.asyncAfter(deadline: due) { [weak self] in self?.count() }
    }
    started = .now()
    let (whole, region, zoomed, size) = lock.withLock {
      defer {
        waiting.whole = nil
        waiting.region = nil
        waiting.resized = false
      }
      return (waiting.whole, waiting.region, waiting.zoomed, waiting.size)
    }
    if binner == nil, whole != nil || region != nil { binner = HistogramBinner(device: device) }
    var frames = 0
    if let whole, let h = binner?.histogram(of: whole.texture) {
      held = h
      frames += 1
    }
    if !zoomed { regionClipping = [] }
    if let region, let h = binner?.histogram(of: region.texture) {
      regionClipping = h.clipping
      frames += 1
    }
    let reading = held.flatMap { h in
      size.width > 0 && size.height > 0
        ? Reading(histogram: h, drawing: HistogramDrawing(h, size: size), clipping: h.clipping.union(regionClipping))
        : nil
    }
    lock.withLock {
      waiting.counted += frames
      waiting.scheduled = false
      if waiting.whole != nil || waiting.region != nil || waiting.resized { schedule() }
      guard waiting.active, let reading else { return }
      // one on its way is replaced: the main actor shows the latest
      let posted = waiting.reading != nil
      waiting.reading = reading
      guard !posted else { return }
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          guard let self, let reading = self.takeReading() else { return }
          self.show(self, reading)
        }
      }
    }
  }

  private func takeReading() -> Reading? {
    lock.withLock {
      defer { waiting.reading = nil }
      return waiting.reading
    }
  }
}
