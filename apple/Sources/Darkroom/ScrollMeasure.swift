import AppKit
import QuartzCore

/// scrolls the inspector's shown pane and measures the main thread while it
/// does (apple/scripts/scroll-check): precise scroll events, one a display
/// frame, handed to the pane's own scroll view, so that neither the pointer
/// nor the focus moves. they have no phases: AppKit follows a gesture with
/// phases on a thread of its own, from the window server's events, and
/// moves nothing for one made in the app. the rows come and go the same way
@MainActor
final class ScrollMeasure: NSObject {
  /// of each display frame, in ms: how long the main thread worked, and how
  /// long the frame was
  private(set) var work: [Double] = [], length: [Double] = []
  /// how far the content moved in all, in points
  private(set) var distance = 0.0
  /// a frame longer than this missed its refresh at 120 Hz
  static let late = 12.5

  private let scroll: NSScrollView
  private let deltas: [Double]
  /// called as each frame ends
  private let each: () -> Void
  private var index = 0
  private var link: CADisplayLink?
  private var observers: [CFRunLoopObserver] = []
  private var woke: CFTimeInterval?, last: CFTimeInterval?
  private var busy = 0.0
  private var done: CheckedContinuation<Void, Never>?

  /// `events` swipe events of `speed` points each, down the pane and back
  /// up when it reaches an end, slowing at last as a swipe does
  init(_ scroll: NSScrollView, speed: Double, events: Int, each: @escaping () -> Void = {}) {
    self.scroll = scroll
    self.each = each
    let room = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
    var at = scroll.contentView.bounds.minY, step = -speed
    var deltas: [Double] = []
    for _ in 0..<events {
      if at - step > room || at - step < 0 { step = -step }
      at -= step
      deltas.append(step)
    }
    while abs(step) > 0.6 {
      step *= 0.95
      deltas.append(step)
    }
    self.deltas = deltas
  }

  func run() async {
    await withCheckedContinuation { c in
      done = c
      // the run loop's turns, from waking until it sleeps again: Core
      // Animation commits in an observer that runs before the last
      let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, .min) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.woke = CACurrentMediaTime() }
      }
      let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { [weak self] _, _ in
        MainActor.assumeIsolated {
          guard let self, let woke = self.woke else { return }
          self.busy += CACurrentMediaTime() - woke
          self.woke = nil
        }
      }
      observers = [wake, sleep].compactMap { $0 }
      for o in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes) }
      link = (scroll.window?.screen ?? NSScreen.main)?.displayLink(target: self, selector: #selector(tick))
      link?.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
      link?.add(to: .main, forMode: .common)
      if link == nil { end() }
    }
  }

  private func end() {
    link?.invalidate()
    for o in observers { CFRunLoopObserverInvalidate(o) }
    done?.resume()
    done = nil
  }

  @objc private func tick(_ link: CADisplayLink) {
    let now = CACurrentMediaTime()
    // this turn's work so far belongs to the frame that ends here
    if let woke { busy += now - woke }
    woke = now
    if let last {
      length.append((now - last) * 1000)
      work.append(busy * 1000)
    }
    last = now
    busy = 0
    guard index < deltas.count else { return end() }
    let before = scroll.contentView.bounds.minY
    if let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                       wheel1: Int32(deltas[index].rounded()), wheel2: 0, wheel3: 0) {
      e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      if let event = NSEvent(cgEvent: e) { scroll.scrollWheel(with: event) }
    }
    index += 1
    distance += abs(scroll.contentView.bounds.minY - before)
    each()
  }

  /// the scroll view of the pane that shows. the others wait beside the
  /// window, or under it (Aside, UnderPane)
  static func pane(in window: NSWindow) -> NSScrollView? {
    guard let content = window.contentView else { return nil }
    var views = [content], i = 0
    while i < views.count {
      views += views[i].subviews
      i += 1
    }
    return views.lazy.compactMap { $0 as? NSScrollView }.first {
      let f = $0.convert($0.bounds, to: nil)
      // the sidebar is at the left
      return f.height > 200 && f.midX > content.bounds.midX && content.bounds.contains(CGPoint(x: f.midX, y: f.midY))
        && ($0.documentView?.frame.height ?? 0) > f.height
    }
  }
}

/// the pointer resting on the pane while its rows pass under it: each
/// header made gets it as a real pointer's tracking gives it, and loses it
/// to the next. events made in the app reach no hover, and the user's
/// pointer is not to be moved
@MainActor
final class SimulatedPointer {
  private var left: ((Bool) -> Void)?
  private var next = 0
  private var top: Double?

  init() { HeaderHover.made = [] }

  /// a frame has ended, with the pane at `y`: the pointer is over another
  /// row each `row` points
  func moved(to y: Double, row: Double = 32) {
    guard let made = HeaderHover.made, abs(y - (top ?? -row)) >= row else { return }
    top = y
    left?(false)
    left = nil
    // one a few rows in from the edge it came in at
    next = max(next, made.count - 8)
    guard next < made.count else { return }
    made[next](true)
    left = made[next]
    next += 1
  }

  func end() {
    left?(false)
    HeaderHover.made = nil
  }
}
