import CoreGraphics
import Foundation
import Metal

/// keeps the histogram of an image open for editing up to date with the
/// frames the canvas is given, while something shows it: otherwise it
/// counts nothing. it always describes the whole image. a frame at fit is
/// that already, drafts included; zoomed in, a frame of an edit it has not
/// counted yet makes it ask for a small render of the whole image. the
/// render thread only leaves it a texture: the counting and the shape are
/// made on a queue of its own, and the main actor is handed the outcome.
/// the shape follows every frame, but the scale it is drawn at only an edit
/// that has settled: a draft's own differs a little, and a drag would end
/// with a jump
public final class LiveHistogram: @unchecked Sendable {
  public struct Reading: Sendable {
    public let histogram: PhotoHistogram
    /// what it is drawn at (PhotoHistogram.scale)
    public let scale: Double
    public let drawing: HistogramDrawing
  }

  /// no more often than this: more would not be seen, and costs the main
  /// thread
  static let interval = 1.0 / 60

  /// a frame of the whole image to count
  private struct Whole {
    let texture: MTLTexture
    let edit: UInt64
    let draft: Bool
  }

  private struct Waiting {
    var active = false
    var size = CGSize.zero
    /// the latest frame of the whole image not counted yet
    var whole: Whole?
    /// one that sets the scale, which a later frame that does not replaced
    var passed: Whole?
    /// the edit of the latest frame that was not a draft, of a region too
    var settled: UInt64?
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
  private var held: (histogram: PhotoHistogram, edit: UInt64, draft: Bool)?
  /// the scale in use, and the edit it is of
  private var scale: (value: Double, edit: UInt64)?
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
      // it was not counted: a region of that edit asks for the whole image
      if waiting.whole != nil { waiting.wholeEdit = nil }
      waiting.whole = nil
      waiting.passed = nil
      waiting.requested = nil
      waiting.reading = nil
      // what was counted may not have been shown
      if active { schedule() }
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

  /// a frame the canvas is given; `draft`: at a fraction of the resolution,
  /// as while a setting is dragged; `whole`: of the whole image. any thread
  public func frame(_ texture: MTLTexture, edit: UInt64, draft: Bool, whole: Bool) {
    let ask = lock.withLock { () -> Bool in
      guard waiting.active else { return false }
      waiting.zoomed = !whole
      if whole {
        replace(with: Whole(texture: texture, edit: edit, draft: draft))
        if !draft { waiting.settled = edit }
        waiting.requested = nil
        schedule()
        return false
      }
      if !draft, waiting.settled != edit {
        waiting.settled = edit
        // its whole image may have been counted already
        schedule()
      }
      guard waiting.wholeEdit != edit, waiting.requested != edit else { return false }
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
      replace(with: Whole(texture: texture, edit: frame.edit, draft: false))
      schedule()
    }
  }

  /// whether an overview is still of use, before it is rendered
  public var wantsOverview: Bool { lock.withLock { waiting.active && waiting.requested != nil } }

  // the lock held
  private func replace(with next: Whole) {
    if let last = waiting.whole, last.edit == waiting.settled, next.edit != last.edit || next.draft {
      waiting.passed = last
    }
    waiting.whole = next
    waiting.wholeEdit = next.edit
  }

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
    let (frames, settled, size) = lock.withLock {
      defer {
        waiting.whole = nil
        waiting.passed = nil
        waiting.resized = false
      }
      return ([waiting.passed, waiting.whole].compactMap { $0 }, waiting.settled, waiting.size)
    }
    if binner == nil, !frames.isEmpty { binner = HistogramBinner(device: device) }
    // zoomed in, the edit may have settled after it was counted
    adapt(settled)
    var counted = 0
    for frame in frames {
      guard let h = binner?.histogram(of: frame.texture) else { continue }
      held = (h, frame.edit, frame.draft)
      counted += 1
      adapt(settled)
    }
    let reading = held.flatMap { held in
      let scale = scale?.value ?? held.histogram.scale
      return size.width > 0 && size.height > 0
        ? Reading(histogram: held.histogram, scale: scale,
                  drawing: HistogramDrawing(held.histogram, scale: scale, size: size)) : nil
    }
    lock.withLock {
      waiting.counted += counted
      waiting.scheduled = false
      if waiting.whole != nil || waiting.resized { schedule() }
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

  /// on the queue: takes the scale of what is held if its edit has settled,
  /// or if there is none yet. a draft of that edit (the window resized) does
  /// not replace the scale of its sharp frame
  private func adapt(_ settled: UInt64?) {
    guard let held else { return }
    if scale == nil || held.edit == settled && !(held.draft && scale?.edit == held.edit) {
      scale = (held.histogram.scale, held.edit)
    }
  }

  private func takeReading() -> Reading? {
    lock.withLock {
      defer { waiting.reading = nil }
      return waiting.reading
    }
  }
}
