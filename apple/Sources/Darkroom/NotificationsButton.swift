import AppKit
import DarktableKit
import SwiftUI

/// in the toolbar, whatever there is to tell: a change of a toolbar item
/// through SwiftUI rebuilds the toolbar. AppKit's button, which follows the
/// model by itself, as ModeControl does, and always has the same size
struct NotificationsItem: NSViewRepresentable {
  let model: EditorModel

  func makeNSView(context: Context) -> NotificationsButton { NotificationsButton(model) }
  func updateNSView(_ button: NotificationsButton, context: Context) {}
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NotificationsButton, context: Context) -> CGSize? {
    nsView.intrinsicContentSize
  }
}

/// a bell: with a ring while something runs, a badge after a problem that was
/// not read, and a click for the history. the toast is beside it
final class NotificationsButton: NSButton, NSPopoverDelegate {
  /// for test scripts: the one in the window
  static weak var current: NotificationsButton?

  private let model: EditorModel
  private var all: Notifications { model.notifications }
  private struct Symbol: Equatable { let name: String, size: CGFloat }
  private var symbol: Symbol? {
    didSet {
      image = symbol.flatMap {
        NSImage(systemSymbolName: $0.name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: $0.size, weight: .regular))
      }
    }
  }
  private let ring = RingView()
  private(set) lazy var toast = ToastPanel(all, from: self)
  private(set) var history: NSPopover?
  /// it goes on until it has faded
  private var closing: NSPopover?
  /// the press that closed the history does not open it again
  private var closedBy: TimeInterval?
  private var pressedAt: TimeInterval?

  init(_ model: EditorModel) {
    self.model = model
    super.init(frame: .zero)
    bezelStyle = .toolbar
    imagePosition = .imageOnly
    title = ""
    toolTip = "Notifications"
    setAccessibilityLabel("Notifications")
    target = self
    action = #selector(pressed)
    addSubview(ring)
    follow()
    followTitle()
    for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(mainChanged), name: name, object: nil)
    }
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override var intrinsicContentSize: NSSize { NSSize(width: 36, height: 28) }

  override func layout() {
    super.layout()
    ring.frame = bounds
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { Self.current = self }
    dim()
    // in full screen the toolbar has a window of its own
    Task { @MainActor [weak self] in self?.show() }
  }

  /// AppKit dims the bell with the window, and not what is ours
  private func dim() {
    let isActive = window?.isMainWindow == true
    ring.alphaValue = isActive ? 1 : 0.5
    toast.isActive = isActive
  }

  @objc private func mainChanged(_ notification: Notification) {
    if notification.object as? NSWindow === window { dim() }
  }

  private func follow() {
    withObservationTracking {
      let ring = all.ring, isUnseen = all.hasUnseen
      let symbol = Symbol(name: isUnseen ? "bell.badge.fill" : "bell", size: ring == .none ? 15 : 11)
      // not at each step of the progress
      if symbol != self.symbol { self.symbol = symbol }
      self.ring.value = ring
      setAccessibilityValue(Self.words(ring, isUnseen))
      _ = (all.toast, all.isOpen)
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.follow()
        self?.show()
      }
    }
  }

  /// what moves the window's title, which the toast keeps clear of
  private func followTitle() {
    withObservationTracking {
      _ = (model.title, model.sourceTitle, model.gridShown, model.sidebarPresented, model.inspectorPresented)
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.followTitle()
        self?.toast.place()
        // and once the panel has slid
        try? await Task.sleep(for: .milliseconds(400))
        self?.toast.place()
      }
    }
  }

  private static func words(_ ring: Notifications.Ring, _ isUnseen: Bool) -> String {
    let running: String? = switch ring {
    case .none: nil
    case .unknown: "In progress"
    case .part(let done): "\(done.formatted(.percent.precision(.fractionLength(0)))) done"
    }
    return [running, isUnseen ? "New problem" : nil].compactMap(\.self).joined(separator: ", ")
  }

  private func show() {
    // with the interface hidden it is in no window, and the toast goes with it
    guard window != nil else { return toast.show(nil) }
    toast.show(all.toast)
    if all.isOpen, history == nil { openHistory() } else if !all.isOpen { history?.performClose(nil) }
  }

  // MARK: the history

  override func mouseDown(with event: NSEvent) {
    pressedAt = event.timestamp
    super.mouseDown(with: event)
  }

  @objc private func pressed() {
    defer { (pressedAt, closedBy) = (nil, nil) }
    if let pressedAt, pressedAt == closedBy { return }
    if all.isOpen { all.close() } else { all.open() }
  }

  private func openHistory() {
    let popover = NSPopover(), content = NSHostingController(rootView: HistoryView(all: all) { [model] in model.showInFinder(files: $0) })
    content.sizingOptions = .preferredContentSize
    popover.contentViewController = content
    popover.behavior = .transient
    // the background is the arrow's too
    popover.hasFullSizeContent = true
    popover.animates = !Motion.isReduced
    popover.delegate = self
    history = popover
    popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
  }

  func popoverWillClose(_ notification: Notification) {
    closedBy = NSApp.currentEvent.flatMap { $0.type == .leftMouseDown ? $0.timestamp : nil }
    // now, and not once it is gone: it may be opened again meanwhile
    (closing, history) = (history, nil)
    all.close()
  }
}

/// how far what runs is, around the bell. it turns if that is not known, and
/// with Reduce Motion a part of it stands still
final class RingView: NSView {
  private let track = CAShapeLayer(), arc = CAShapeLayer()
  private static let side: CGFloat = 22, turn = "turn"

  var value = Notifications.Ring.none {
    didSet {
      guard value != oldValue else { return }
      isHidden = value == .none
      needsDisplay = true
    }
  }

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    isHidden = true
    for layer in [track, arc] {
      layer.fillColor = nil
      layer.lineWidth = 2
      layer.lineCap = .round
      self.layer?.addSublayer(layer)
    }
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(optionsChanged),
                                                      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  @objc private func optionsChanged() { needsDisplay = true }

  override var wantsUpdateLayer: Bool { true }
  // the button's
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func isAccessibilityElement() -> Bool { false }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let side = Self.side, circle = CGMutablePath()
    // from the top, clockwise
    circle.addArc(center: CGPoint(x: side / 2, y: side / 2), radius: side / 2 - 1, startAngle: .pi / 2, endAngle: -1.5 * .pi, clockwise: true)
    for layer in [track, arc] {
      layer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
      layer.position = CGPoint(x: bounds.midX, y: bounds.midY)
      layer.path = circle
    }
    CATransaction.commit()
  }

  // the colors are the appearance's
  override func updateLayer() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    track.strokeColor = NSColor.tertiaryLabelColor.cgColor
    arc.strokeColor = NSColor.labelColor.cgColor
    let turns = value == .unknown && !Motion.isReduced
    switch value {
    case .none: break
    case .unknown: arc.strokeEnd = 0.25
    // a start can be seen
    case .part(let done): arc.strokeEnd = max(done, 0.02)
    }
    if turns != (arc.animation(forKey: Self.turn) != nil) {
      if turns {
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        (turn.fromValue, turn.toValue) = (0, -2 * Double.pi)
        (turn.duration, turn.repeatCount) = (1.2, .infinity)
        // out of the window it would end
        turn.isRemovedOnCompletion = false
        arc.add(turn, forKey: Self.turn)
      } else {
        arc.removeAnimation(forKey: Self.turn)
      }
    }
    CATransaction.commit()
  }
}

/// the toast, straight on the title bar to the left of the button, between the
/// window's title and it. a window of its own without anything drawn behind the
/// text: in the toolbar it would have to be an item that changes its size, and
/// over the title bar no view of the window's content shows. it never has the
/// keyboard: what it offers is in the history too
@MainActor
final class ToastPanel {
  static let height: CGFloat = 28
  /// beside the title and the button
  private static let gap: CGFloat = 12
  /// with less there is nothing to read, and the button tells enough
  private static let least: CGFloat = 120

  private final class Panel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
  }

  /// a click counts though the panel is not the key window
  private final class Host: NSHostingView<ToastView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }

  private final class Content: NSView {
    var onPointer: ((Bool) -> Void)?

    // the panel is never the key window, so not SwiftUI's onHover
    override func updateTrackingAreas() {
      trackingAreas.forEach(removeTrackingArea)
      addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
      super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { onPointer?(true) }
    override func mouseExited(with event: NSEvent) { onPointer?(false) }
  }

  private let all: Notifications
  private weak var button: NotificationsButton?
  private let content = Content()
  private var panel: Panel?
  private var host: Host?
  private var shown: ToastView?
  var isActive = true {
    didSet {
      guard isActive != oldValue, let entry = shown?.entry else { return }
      let view = ToastView(all: all, entry: entry, isActive: isActive)
      shown = view
      host?.rootView = view
    }
  }

  init(_ all: Notifications, from button: NotificationsButton) {
    (self.all, self.button) = (all, button)
    content.onPointer = { [all] in all.hold(.pointer, $0) }
    NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSWindow.didResizeNotification, object: nil)
  }

  /// for test scripts
  var window: NSWindow? { panel?.parent == nil || shown == nil ? nil : panel }

  /// not during the window's layout
  @objc private func resized(_ notification: Notification) {
    guard shown != nil, let window = notification.object as? NSWindow, window !== panel else { return }
    Task { self.place() }
  }

  func show(_ entry: Notifications.Entry?) {
    guard let entry, let window = button?.window, window.isVisible else { return hide() }
    let view = ToastView(all: all, entry: entry, isActive: isActive), isNew = shown?.entry.id != entry.id
    shown = view
    if let host { host.rootView = view } else {
      let host = Host(rootView: view)
      host.sizingOptions = []
      content.addSubview(host)
      self.host = host
    }
    place()
    if isNew, let panel, panel.parent != nil { appear(panel) }
  }

  /// where there is room for it now, or not at all
  func place() {
    guard let shown, let host, let button, let window = button.window else { return }
    let panel = panel ?? make(), at = button.convert(button.bounds, to: nil)
    let end = at.minX - Self.gap, room = end - titleEnd(in: window) - Self.gap
    let width = room < Self.least ? 0 : NSHostingController(rootView: shown).sizeThatFits(in: NSSize(width: room, height: Self.height)).width
    // what runs does not get narrower
    guard width > 0, width <= room + 1 else {
      if panel.parent != nil { remove() }
      return
    }
    let frame = window.convertToScreen(NSRect(x: end - width, y: at.midY - Self.height / 2, width: width, height: Self.height))
    if panel.frame != frame { panel.setFrame(frame, display: true) }
    host.frame = NSRect(origin: .zero, size: frame.size)
    guard panel.parent !== window else { return }
    panel.parent?.removeChildWindow(panel)
    panel.alphaValue = 1
    window.addChildWindow(panel, ordered: .above)
  }

  /// where the title's text ends, in the window. it is the system's own field
  private func titleEnd(in window: NSWindow) -> CGFloat {
    func field(_ view: NSView) -> NSTextField? {
      if let field = view as? NSTextField, field.stringValue == window.title, !field.isHiddenOrHasHiddenAncestor { return field }
      return view.subviews.lazy.compactMap(field).first
    }
    // beside the content, in the frame's own views
    let bars = window.contentView?.superview?.subviews.filter { $0 !== window.contentView } ?? []
    guard !window.title.isEmpty, let title = bars.lazy.compactMap(field).first else { return 160 }
    let at = title.convert(title.bounds, to: nil)
    return min(at.minX + title.intrinsicContentSize.width, at.maxX)
  }

  private func hide() {
    guard shown != nil else { return }
    shown = nil
    guard let panel, panel.parent != nil else { return remove() }
    // a fade, with Reduce Motion too
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.25
      panel.animator().alphaValue = 0
    } completionHandler: { [weak self] in
      // another may have come meanwhile
      MainActor.assumeIsolated { if let self, self.shown == nil { self.remove() } }
    }
  }

  private func remove() {
    guard let panel else { return }
    panel.parent?.removeChildWindow(panel)
    panel.orderOut(nil)
    // kept, its progress bar did not follow a change of the appearance
    guard shown == nil else { return }
    host?.removeFromSuperview()
    host = nil
  }

  private func appear(_ panel: Panel) {
    panel.alphaValue = 0
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.25
      panel.animator().alphaValue = 1
    } completionHandler: { [weak self] in MainActor.assumeIsolated { self?.appeared() } }
  }

  /// it may have come under the pointer
  private func appeared() {
    let pointer = NSEvent.mouseLocation
    guard let window, window.frame.contains(pointer), NSWindow.windowNumber(at: pointer, belowWindowWithWindowNumber: 0) == window.windowNumber else { return }
    all.hold(.pointer, true)
  }

  private func make() -> Panel {
    let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    // set, a click between the letters is the toast's too
    panel.ignoresMouseEvents = false
    panel.isReleasedWhenClosed = false
    panel.isRestorable = false
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
    panel.identifier = .init("toast")
    panel.contentView = content
    self.panel = panel
    return panel
  }
}
