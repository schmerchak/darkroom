import AppKit
import DarktableKit
import SwiftUI

/// the photos of the sidebar's row, in a panel under the canvas that opens
/// and closes, its top edge to be dragged. gray, as the bar under it
struct FilmstripPanel: View {
  let model: EditorModel
  /// made as it is first shown, and kept
  @State private var made = false

  var body: some View {
    let shown = model.filmstripShown, height = model.filmstripHeight
    ZStack(alignment: .top) {
      if made || shown { Filmstrip(model: model).frame(height: height) }
    }
    // it slides under the bar as it is, rather than have its cells laid out
    // at every height on the way
    .frame(height: shown ? height : 0, alignment: .top)
    .frame(maxWidth: .infinity)
    .clipped()
    .accessibilityHidden(!shown)
    .onChange(of: shown, initial: true) { if shown { made = true } }
  }
}

private struct Filmstrip: NSViewRepresentable {
  let model: EditorModel

  func makeNSView(context: Context) -> FilmstripView { FilmstripView(model) }
  func updateNSView(_ view: FilmstripView, context: Context) { view.isClickable = !model.cropping
    view.isShown = model.filmstripShown
  }
}

/// it follows the model by itself: another photo changes two cells, and no
/// SwiftUI view
final class FilmstripView: NSView, NSCollectionViewDataSource {
  private let model: EditorModel
  private let scroll = StripScrollView()
  let strip = StripCollectionView()
  private let layoutOfCells = StripLayout()
  private let edge: StripEdge
  private let line = NSBox()
  private let empty = NSTextField(labelWithString: "No Photos")
  private var shown: Int?
  /// what the cells show: the model's may be another by the time it tells
  private var list = PhotoList()
  /// what was last wanted of the thumbnails
  private var wanted: (places: Range<Int>, pixels: Int)?

  /// in crop mode the strip shows, and takes no clicks (design, 3)
  var isClickable = true {
    didSet { if isClickable != oldValue { strip.alphaValue = isClickable ? 1 : 0.4 } }
  }

  init(_ model: EditorModel) {
    self.model = model
    edge = StripEdge(model)
    super.init(frame: .zero)
    strip.collectionViewLayout = layoutOfCells
    strip.register(PhotoCell.self, forItemWithIdentifier: PhotoCell.id)
    strip.dataSource = self
    strip.backgroundColors = [.clear]
    strip.onClick = { [weak self] place in
      guard let self, model.library.list.photos.indices.contains(place) else { return }
      model.open(model.library.list.photos[place])
    }
    strip.setAccessibilityLabel("Filmstrip")
    scroll.documentView = strip
    scroll.drawsBackground = false
    scroll.hasHorizontalScroller = true
    // one that takes room of its own would cover the marks
    scroll.scrollerStyle = .overlay
    scroll.horizontalScrollElasticity = .allowed
    scroll.verticalScrollElasticity = .none
    line.boxType = .separator
    empty.textColor = .secondaryLabelColor
    for view in [scroll, empty, line, edge] { addSubview(view) }
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                           object: scroll.contentView)
    model.filmstrip = self
    reload(centered: true)
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override var isFlipped: Bool { true }
  /// closed, it still lies behind the bar under it
  var isShown = true
  override func hitTest(_ point: NSPoint) -> NSView? { isClickable && isShown ? super.hitTest(point) : nil }

  override func layout() {
    super.layout()
    line.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
    edge.frame = NSRect(x: 0, y: 0, width: bounds.width, height: StripEdge.height)
    empty.sizeToFit()
    empty.setFrameOrigin(NSPoint(x: ((bounds.width - empty.frame.width) / 2).rounded(), y: ((bounds.height - empty.frame.height) / 2).rounded()))
    guard scroll.frame != bounds else { return }
    let isTaller = scroll.frame.height != bounds.height
    scroll.frame = bounds
    if isTaller {
      layoutOfCells.strip = FilmstripLayout(height: bounds.height)
      layoutOfCells.invalidateLayout()
      fitStrip()
      strip.layoutSubtreeIfNeeded()
    }
    // the cells' sizes are others, or there is more or less room
    if let shown { reveal(shown) }
    want()
  }

  // MARK: following the model

  func listChanged(_ change: LibraryBrowser.Change) {
    switch change {
    case .source: reload(centered: true)
    case .photos: reload(centered: false)
    // its cells are all one size
    case .shapes: list = model.library.list
    case .marks(let photos): for photo in photos { refresh(photo) }
    }
  }

  private func reload(centered: Bool) {
    // photos come and go while a folder is added: what is in sight stays
    let isNew = model.photo.map { list.place(of: $0) == nil && model.library.list.place(of: $0) != nil } ?? false
    let held = centered || isNew ? nil : anchor
    list = model.library.list
    empty.isHidden = !list.photos.isEmpty || !model.library.isLoaded
    shown = model.photo
    wanted = nil
    strip.reloadData()
    fitStrip()
    strip.layoutSubtreeIfNeeded()
    if centered { scroll.scroll(to: 0) }
    if let held, let place = list.place(of: held.photo) {
      scrolledTo = layoutOfCells.strip.frame(of: place).minX - held.x
    } else if let shown {
      reveal(shown)
    }
    want()
  }

  /// a photo in sight that is still listed, and how far into the strip it is:
  /// the one in the window, or else the first
  private var anchor: (photo: Int, x: Double)? {
    let visible = scroll.contentView.bounds, places = layoutOfCells.strip.places(from: visible.minX, to: visible.maxX, of: list.photos.count)
    let staying = list.photos[places].map(\.id).filter { model.library.list.place(of: $0) != nil }
    guard let photo = staying.first(where: { $0 == model.photo }) ?? staying.first, let place = list.place(of: photo) else { return nil }
    return (photo, layoutOfCells.strip.frame(of: place).minX - visible.minX)
  }

  /// as wide as its cells now, before anything scrolls (setFrameSize)
  private func fitStrip() { strip.setFrameSize(scroll.contentSize) }

  /// another photo is in the window
  func photoChanged() {
    guard model.photo != shown else { return }
    let last = shown
    shown = model.photo
    if let last { refresh(last) }
    guard let shown else { return }
    refresh(shown)
    reveal(shown)
  }

  /// a thumbnail came, or the marks are others
  func refresh(_ photo: Int) {
    guard let place = model.library.list.place(of: photo),
          let cell = strip.item(at: IndexPath(item: place, section: 0)) as? PhotoCell else { return }
    fill(cell, place)
  }

  private func reveal(_ photo: Int) {
    guard let place = model.library.list.place(of: photo), bounds.width > 0 else { return }
    let now = scroll.contentView.bounds.minX
    let to = layoutOfCells.strip.offset(showing: place, from: now, width: bounds.width, of: model.library.list.photos.count)
    if to != now { scroll.scroll(to: to) }
  }

  @objc private func scrolled() { want() }

  /// for test scripts: the cells in sight as they are drawn
  var cells: [(photo: LibraryPhoto, cell: PhotoCell)] {
    strip.visibleItems().compactMap { item in
      strip.indexPath(for: item).flatMap { path in (item as? PhotoCell).map { (model.library.list.photos[path.item], $0) } }
    }.sorted { $0.cell.view.frame.minX < $1.cell.view.frame.minX }
  }
  var scrolledTo: Double {
    get { scroll.contentView.bounds.minX }
    set { scroll.scroll(to: min(max(newValue, 0), max(strip.frame.width - scroll.contentView.bounds.width, 0))) }
  }

  /// the thumbnails in sight, and those a strip's width around
  private func want() {
    // it hears of the list, and is laid out, out of sight too
    guard model.filmstripShown else { return }
    let photos = model.library.list.photos, visible = scroll.contentView.bounds
    let pixels = Int(layoutOfCells.strip.side * (window?.backingScaleFactor ?? 2))
    let places = layoutOfCells.strip.places(from: visible.minX, to: visible.maxX, of: photos.count)
    if let wanted, wanted == (places, pixels) { return }
    wanted = (places, pixels)
    model.thumbnails.want("strip", visible: photos[places].map(\.id),
                          near: layoutOfCells.strip.near(places, of: photos.count).map { photos[$0].id }, pixels: pixels)
  }

  /// out of sight it wants none
  func hidden() {
    wanted = nil
    model.thumbnails.want("strip", visible: [], pixels: 1)
    if let view = window?.firstResponder as? NSView, view.isDescendant(of: self) { window?.makeFirstResponder(nil) }
  }
  func willShow() {
    if let shown { reveal(shown) }
    want()
  }

  // MARK: cells

  func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { model.library.list.photos.count }

  func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
    let cell = view.makeItem(withIdentifier: PhotoCell.id, for: path) as! PhotoCell
    fill(cell, path.item)
    return cell
  }

  private func fill(_ cell: PhotoCell, _ place: Int) {
    let photo = model.library.list.photos[place]
    let pixels = Int(layoutOfCells.strip.side * (window?.backingScaleFactor ?? 2))
    cell.show(photo, model.thumbnails.thumbnail(of: photo.id, pixels: pixels), isCurrent: photo.id == model.photo) { [weak model] in
      model?.open(photo)
    }
  }
}

/// NSCollectionView's own flow layout works out every cell's place as it
/// changes, and a library can hold tens of thousands
final class StripLayout: NSCollectionViewLayout {
  var strip = FilmstripLayout(height: FilmstripLayout.standard)
  private var count: Int { collectionView?.numberOfItems(inSection: 0) ?? 0 }

  override var collectionViewContentSize: NSSize { NSSize(width: strip.width(of: count), height: strip.height) }

  override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
    strip.places(from: rect.minX, to: rect.maxX, of: count).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
  }

  override func layoutAttributesForItem(at path: IndexPath) -> NSCollectionViewLayoutAttributes? {
    let attributes = NSCollectionViewLayoutAttributes(forItemWith: path)
    attributes.frame = strip.frame(of: path.item)
    return attributes
  }

  override func shouldInvalidateLayout(forBoundsChange bounds: NSRect) -> Bool { false }
}

final class StripCollectionView: NSCollectionView {
  var onClick: ((Int) -> Void)?

  override var acceptsFirstResponder: Bool { true }

  // AppKit makes it as narrow as the panel each time that is resized, and as
  // wide as its cells again later, in the inspector's animation when there
  // is one: meanwhile it scrolled back to its start
  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(NSSize(width: max(size.width, collectionViewLayout?.collectionViewContentSize.width ?? 0), height: size.height))
  }

  // as it is pressed, as in Lightroom
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    if let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) { onClick?(path.item) }
  }

  // the arrow keys step through the photos wherever the window has no other
  // use for them (LeftoverKeys). straight there: the window, while it is the
  // active one, takes them from a focused view and does nothing. the rest go
  // by the window, which asks the menus for a plain letter
  override func keyDown(with event: NSEvent) {
    let isArrow = (123...126).contains(event.keyCode)
      && event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
    (isArrow ? window?.nextResponder : nextResponder)?.keyDown(with: event)
  }
}

/// a mouse's wheel, which only scrolls up and down, scrolls it along
private final class StripScrollView: NSScrollView {
  override func scrollWheel(with event: NSEvent) {
    guard !event.hasPreciseScrollingDeltas, event.scrollingDeltaX == 0, let strip = documentView else { return super.scrollWheel(with: event) }
    let most = max(strip.frame.width - contentView.bounds.width, 0)
    // a wheel scrolls in lines
    scroll(to: min(max(contentView.bounds.minX - event.scrollingDeltaY * 16, 0), most))
  }

  func scroll(to x: Double) {
    contentView.scroll(to: NSPoint(x: x, y: 0))
    reflectScrolledClipView(contentView)
  }
}

/// the panel's top edge. the photo is scaled while it is held, and rendered
/// once it is let go
private final class StripEdge: NSView {
  static let height = 8.0
  private let model: EditorModel

  init(_ model: EditorModel) {
    self.model = model
    super.init(frame: .zero)
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override func resetCursorRects() { addCursorRect(bounds, cursor: .rowResize) }

  override func mouseDown(with event: NSEvent) {
    var last = event
    let start = event.locationInWindow.y
    model.filmstripDrag(.began)
    // events are taken here until it is let go: the panel, and this with it,
    // may close on the way
    while last.type != .leftMouseUp, let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
      last = next
      model.filmstripDrag(.moved(up: next.locationInWindow.y - start))
    }
    model.filmstripDrag(.ended)
  }
}

/// what a photo's cell in the filmstrip and in the grid share: its picture,
/// its marks, the symbol of a file that cannot be shown, and what VoiceOver
/// has of them. where they go and how the selected ones look is each one's own
class ThumbnailCellView: NSView {
  let picture = CALayer()
  let problem = NSImageView()
  let marksView: MarksView
  private var open: () -> Void = {}
  var image: CGImage? { picture.contents.map { $0 as! CGImage } }
  var isDimmed: Bool { picture.opacity < 1 }

  init(_ style: MarksView.Style, problem size: NSFont.TextStyle) {
    marksView = MarksView(style)
    super.init(frame: .zero)
    wantsLayer = true
    picture.contentsGravity = .resizeAspect
    addStill(picture)
    problem.contentTintColor = .secondaryLabelColor
    problem.symbolConfiguration = .init(textStyle: size)
    addSubview(problem)
    addSubview(marksView)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  override func accessibilityPerformPress() -> Bool { open(); return true }

  /// without animations: a cell is another photo's from one moment to the next
  func addStill(_ new: CALayer) {
    let still = ["contents", "bounds", "position", "opacity", "backgroundColor", "borderColor", "hidden", "contentsGravity"]
    new.actions = Dictionary(uniqueKeysWithValues: still.map { ($0, NSNull()) })
    layer?.addSublayer(new)
  }

  func show(_ photo: LibraryPhoto, _ thumbnail: Thumbnail?, isSelected: Bool, open: @escaping () -> Void) {
    if image !== thumbnail?.image { picture.contents = thumbnail?.image }
    let symbol = thumbnail?.state.symbol
    picture.opacity = photo.marks.flag == .reject || symbol != nil ? 0.3 : 1
    problem.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    marksView.marks = photo.marks
    self.open = open
    toolTip = photo.name
    setAccessibilityLabel(photo.name)
    setAccessibilityValue(photo.marks.summary + (thumbnail?.state.note.map { ", \($0)" } ?? ""))
    setAccessibilitySelected(isSelected)
  }
}

/// a photo in the strip: its thumbnail in a square, over its marks
final class PhotoCell: NSCollectionViewItem {
  /// for test scripts: what it draws
  var drawn: (marks: PhotoMarks, image: CGImage?, isCurrent: Bool, isDimmed: Bool)? { (view as? PhotoCellView)?.drawn }
  static let id = NSUserInterfaceItemIdentifier("photo")

  override func loadView() { view = PhotoCellView() }

  func show(_ photo: LibraryPhoto, _ thumbnail: Thumbnail?, isCurrent: Bool, open: @escaping () -> Void) {
    (view as? PhotoCellView)?.show(photo, thumbnail, isSelected: isCurrent, open: open)
  }
}

private final class PhotoCellView: ThumbnailCellView {
  private var isCurrent = false
  var drawn: (marks: PhotoMarks, image: CGImage?, isCurrent: Bool, isDimmed: Bool) { (marksView.marks, image, isCurrent, isDimmed) }

  init() {
    super.init(.under, problem: .title3)
    layer?.cornerRadius = 6
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

  override func show(_ photo: LibraryPhoto, _ thumbnail: Thumbnail?, isSelected: Bool, open: @escaping () -> Void) {
    super.show(photo, thumbnail, isSelected: isSelected, open: open)
    if isCurrent != isSelected || layer?.backgroundColor == nil {
      isCurrent = isSelected
      needsDisplay = true
    }
  }

  override func layout() {
    super.layout()
    let m = FilmstripLayout.margin, side = bounds.width - 2 * m
    picture.frame = CGRect(x: m, y: m, width: side, height: side)
    problem.frame = picture.frame
    marksView.frame = CGRect(x: m, y: m + side, width: side, height: FilmstripLayout.marks)
  }

  override func updateLayer() {
    layer?.backgroundColor = isCurrent ? NSColor.unemphasizedSelectedContentBackgroundColor.cgColor : .clear
  }
}

/// the flag, stars and label a photo has, in the middle. nothing for a photo
/// without
final class MarksView: NSView {
  /// under the photo, or on it, on a dark ground that any photo leaves legible
  enum Style { case under, onPhoto }
  private let style: Style
  private var color: NSColor { style == .under ? .labelColor : .white }
  private var padding: Double { style == .under ? 0 : 6 }
  var marks = PhotoMarks() {
    didSet { if marks != oldValue { needsDisplay = true } }
  }

  init(_ style: Style) {
    self.style = style
    super.init(frame: .zero)
    guard style == .onPhoto else { return }
    wantsLayer = true
    layer?.backgroundColor = NSColor(white: 0, alpha: 0.6).cgColor
    layer?.cornerRadius = 4
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  /// as wide as what it shows needs, up to a width
  func size(within width: Double) -> NSSize {
    guard let needed = prepared(within: width - 2 * padding)?.width else { return .zero }
    return NSSize(width: min(needed + 2 * padding, max(width, 0)), height: 16)
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let prepared = prepared(within: bounds.width - 2 * padding) else { return }
    var x = (bounds.width - prepared.width) / 2
    for part in prepared.parts {
      x += part.before
      part.image?.draw(in: NSRect(x: x, y: (bounds.height - part.size.height) / 2, width: part.size.width, height: part.size.height))
      part.text?.draw(at: NSPoint(x: x, y: (bounds.height - part.size.height) / 2))
      x += part.size.width
    }
  }

  private struct Part {
    var image: NSImage?
    var text: NSAttributedString?
    var before: Double
    var size: NSSize { image?.size ?? text?.size() ?? .zero }
  }

  private func prepared(within room: Double) -> (parts: [Part], width: Double)? {
    let height = 8.0, gap = 4.0
    func image(_ name: String, _ color: NSColor) -> NSImage? {
      NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: height, weight: .regular).applying(.init(paletteColors: [color])))
    }
    func made(_ stars: [Part]) -> (parts: [Part], width: Double) {
      var parts: [Part] = []
      if marks.flag != .none { parts.append(Part(image: image(marks.flag.symbol(on: true), color), before: gap)) }
      parts += stars
      if let label = marks.label { parts.append(Part(image: image("circle.fill", label.nsColor), before: gap)) }
      if !parts.isEmpty { parts[0].before = 0 }
      return (parts, parts.reduce(0) { $0 + $1.before + $1.size.width })
    }
    let star = image("star.fill", color)
    let all = made((0..<marks.stars).map { Part(image: star, before: $0 == 0 ? gap : 0) })
    guard !all.parts.isEmpty else { return nil }
    guard all.width > room, marks.stars > 1 else { return all }
    // too narrow: one star and how many
    let count = NSAttributedString(string: "\(marks.stars)", attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: color])
    return made([Part(image: star, before: gap), Part(text: count, before: 0)])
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
