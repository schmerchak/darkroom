import AppKit
import DarktableKit

/// what a photo's cell in the filmstrip and in the grid share: its picture
/// with its marks on it, the symbol of a file that cannot be shown, and what
/// VoiceOver has of them, and the ring of the selected ones. where the picture
/// and the ring go is each one's own
class ThumbnailCellView: NSView {
  /// one of several is the current one
  enum Selected { case no, beside, current }
  private(set) var selected = Selected.no
  let ring = CALayer()
  let picture = CALayer()
  let problem = NSImageView()
  /// not in the picture's layer, which is dimmed for a reject
  private let label = CALayer(), flag = CALayer(), stars = CALayer()
  private(set) var marks = PhotoMarks()
  private var open: () -> Void = {}
  private var makeMenu: () -> NSMenu? = { nil }
  /// its context menu is open, and it is not selected
  private(set) var isTarget = false
  private(set) var image: CGImage?
  var isDimmed: Bool { picture.opacity < 1 }

  init(problem size: NSFont.TextStyle) {
    super.init(frame: .zero)
    wantsLayer = true
    picture.contentsGravity = .resizeAspect
    addStill(picture)
    problem.contentTintColor = .secondaryLabelColor
    problem.symbolConfiguration = .init(textStyle: size)
    addSubview(problem)
    addStill(ring)
    for mark in [label, flag, stars] { addStill(mark) }
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    // another accent color
    NotificationCenter.default.addObserver(self, selector: #selector(colorsChanged), name: NSColor.systemColorsDidChangeNotification, object: nil)
    // Differentiate Without Color, which the marks are drawn by
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(optionsChanged),
                                                      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
  }

  @objc private func colorsChanged() { needsDisplay = true }
  @objc private func optionsChanged() { needsLayout = true }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  override func accessibilityPerformPress() -> Bool { open(); return true }
  override func accessibilityPerformShowMenu() -> Bool {
    guard let menu = makeMenu() else { return false }
    // it returns once the menu is closed, and VoiceOver would wait for that
    DispatchQueue.main.async { menu.popUp(positioning: nil, at: NSPoint(x: self.bounds.midX, y: self.bounds.midY), in: self) }
    return true
  }
  // where a cell gets the clicks. a Control-click asks no other view
  override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }

  /// without animations: a cell is another photo's from one moment to the next
  func addStill(_ new: CALayer) {
    let still = ["contents", "bounds", "position", "opacity", "backgroundColor", "borderColor", "hidden", "contentsGravity"]
    new.actions = Dictionary(uniqueKeysWithValues: still.map { ($0, NSNull()) })
    layer?.addSublayer(new)
  }

  override func updateLayer() {
    // the user's choice, over the neutral grays of all else beside a photo
    // no accent on a target: it would look selected
    ring.borderColor = (isTarget ? NSColor.labelColor : selected == .current ? .controlAccentColor : .weakerAccent()).cgColor
    ring.isHidden = selected == .no && !isTarget
  }

  func show(_ photo: LibraryPhoto, _ thumbnail: Thumbnail?, _ selected: Selected, isTarget: Bool, menu: @escaping () -> NSMenu?, open: @escaping () -> Void) {
    if self.selected != selected || self.isTarget != isTarget {
      (self.selected, self.isTarget) = (selected, isTarget)
      needsDisplay = true
    }
    if marks != photo.marks || image !== thumbnail?.image { needsLayout = true }
    if image !== thumbnail?.image {
      image = thumbnail?.image
      picture.contents = thumbnail.flatMap { $0.surface ?? $0.image }
    }
    let symbol = thumbnail?.state.symbol
    picture.opacity = photo.marks.flag == .reject || symbol != nil ? 0.3 : 1
    problem.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    marks = photo.marks
    (makeMenu, self.open) = (menu, open)
    toolTip = photo.name
    setAccessibilityLabel(photo.name)
    setAccessibilityValue(photo.marks.summary + (thumbnail?.state.note.map { ", \($0)" } ?? ""))
    setAccessibilitySelected(selected != .no)
  }

  /// once the picture has its place. `side` as in MarksLayout
  func placeMarks(side: Double) {
    let size = picture.contentsGravity == .resizeAspect ? image.map { CGSize(width: $0.width, height: $0.height) } : nil
    let places = MarksLayout(marks, on: MarksLayout.photo(size, in: picture.frame), side: side, within: bounds)
    place(label, places.label, marks.label.map { .label($0, isLettered: NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor) })
    place(flag, places.flag, .flag(marks.flag))
    place(stars, places.stars, places.isCompact ? .count(marks.stars) : .stars(marks.stars))
  }

  private func place(_ layer: CALayer, _ frame: CGRect?, _ mark: MarkImage.Mark?) {
    guard let frame, let mark else { return layer.contents = nil }
    let scale = window?.backingScaleFactor ?? 2
    layer.contents = MarkImage.of(mark, frame.size, scale)
    let margin = MarkImage.margin(frame.height)
    layer.frame = frame.insetBy(dx: -margin, dy: -margin)
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }
}

extension NSColor {
  /// of a selected photo that is not the current one. opaque: over a photo it
  /// would take on its color. for the current appearance, as a layer has it.
  /// `ground`: a whole cell's, which would drown the current one's ring
  static func weakerAccent(ground: Bool = false) -> NSColor {
    let less = (ground ? 0.6 : 0.4) - (NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.15 : 0)
    return controlAccentColor.usingColorSpace(.sRGB)?.blended(withFraction: less, of: .windowBackgroundColor) ?? controlAccentColor
  }
}

/// a photo's marks, light and with a soft shadow. each is drawn once at
/// a size, shadow and all, and every cell shows the same picture of it: a
/// layer's own shadow would be worked out for each cell as they scroll
@MainActor private enum MarkImage {
  enum Mark: Hashable { case label(ColorLabel, isLettered: Bool), flag(PhotoFlag), stars(Int), count(Int) }
  private struct Key: Hashable { let mark: Mark, size: Double, scale: Double }
  private static var made: [Key: CGImage] = [:]
  /// the system's opaque white. the dark appearance's label color lets some
  /// of the photo through, and was lost on a busy one
  private static let light = NSColor.alternateSelectedControlTextColor
  /// around a mark of a size, for its shadow
  static func margin(_ size: Double) -> Double { (size / 2).rounded(.up) }

  static func of(_ mark: Mark, _ size: CGSize, _ scale: Double) -> CGImage? {
    let key = Key(mark: mark, size: size.height, scale: scale)
    if let image = made[key] { return image }
    let image = draw(mark, size, scale)
    made[key] = image
    return image
  }

  private static func draw(_ mark: Mark, _ size: CGSize, _ scale: Double) -> CGImage? {
    let margin = margin(size.height)
    guard let context = CGContext(data: nil, width: Int((size.width + 2 * margin) * scale), height: Int((size.height + 2 * margin) * scale),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.scaleBy(x: scale, y: scale)
    context.translateBy(x: margin, y: margin)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    // a soft one, and close to the edge a dense one: white on a white photo is
    // seen by nothing else. in pixels, whatever the scale
    for blur in [margin, 2, 2] {
      context.setShadow(offset: .zero, blur: blur * scale, color: NSColor.black.cgColor)
      context.beginTransparencyLayer(auxiliaryInfo: nil)
      // the same colors in both appearances
      NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance { draw(mark, size) }
      context.endTransparencyLayer()
    }
    NSGraphicsContext.restoreGraphicsState()
    return context.makeImage()
  }

  private static func draw(_ mark: Mark, _ size: CGSize) {
    func symbol(_ name: String, _ colors: NSColor..., x: Double = 0, weight: NSFont.Weight = .regular) {
      // drawn large and scaled down: a small one has an edge around it, and
      // is as wide as it likes
      let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 128, weight: weight).applying(.init(paletteColors: colors)))
      guard let image else { return }
      let scale = size.height / max(image.size.width, image.size.height)
      let width = image.size.width * scale, height = image.size.height * scale
      image.draw(in: NSRect(x: x + (size.height - width) / 2, y: (size.height - height) / 2, width: width, height: height))
    }
    switch mark {
    case .label(let label, isLettered: false): symbol(label.symbol(isLettered: false), label.nsColor)
    // heavier, as it is a few points high
    case .label(let label, isLettered: true): symbol(label.symbol(isLettered: true), .black, label.nsColor, weight: .semibold)
    // the slash leaves little of the flag
    case .flag(let flag): symbol(flag.symbol(on: true), light, weight: flag == .reject ? .bold : .regular)
    case .stars(let stars): for i in 0..<stars { symbol("star.fill", light, x: Double(i) * MarksLayout.pitch(size.height)) }
    case .count(let stars):
      symbol("star.fill", light)
      let count = NSAttributedString(string: "\(stars)", attributes: [
        .font: NSFont.systemFont(ofSize: size.height * 1.25, weight: .semibold), .foregroundColor: light])
      let box = count.size()
      count.draw(at: NSPoint(x: size.width - box.width, y: (size.height - box.height) / 2))
    }
  }
}

extension PhotoMarks {
  /// what VoiceOver says of them
  var summary: String {
    [flag == .none ? nil : flag.state, stars == 0 ? nil : Self.title(stars: stars), label.map { "\($0.title) label" }]
      .compactMap(\.self).joined(separator: ", ")
  }
}

extension Thumbnail.State {
  /// in the photo's middle
  var symbol: String? {
    switch self {
    case .ready: nil
    case .missing: "questionmark"
    case .offline: "externaldrive.badge.xmark"
    case .damaged: "exclamationmark.triangle"
    }
  }
  var note: String? {
    switch self {
    case .ready: nil
    case .missing: "file not found"
    case .offline: "its disk isn’t connected"
    case .damaged: "can’t be read"
    }
  }
}
