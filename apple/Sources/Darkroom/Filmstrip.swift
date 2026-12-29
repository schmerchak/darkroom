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
    // read only to be told of it before `filmstripShown` (slideFilmstrip)
    let _ = model.filmstripSlides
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
  func updateNSView(_ view: FilmstripView, context: Context) { view.isClickable = !model.cropping }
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
    let dragger = PhotoDragger(model) { [weak model] in model?.unclick(to: $0) }
    strip.dragger = dragger
    strip.onPress = { [weak model] place, event in
      guard let model, model.library.list.photos.indices.contains(place) else { return }
      let photo = model.library.list.photos[place]
      dragger.press(on: photo.id, event) { [weak model] in model?.click(photo, event.modifierFlags) }
    }
    strip.setAccessibilityLabel("Filmstrip")
    scroll.documentView = strip
    scroll.drawsBackground = false
    scroll.hasHorizontalScroller = true
    // one that takes room of its own would cover the photos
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
  override func hitTest(_ point: NSPoint) -> NSView? { isClickable && model.filmstripShown ? super.hitTest(point) : nil }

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
    case .marks(let photos):
      // of thousands, few are in sight
      let these = Set(photos)
      refill { these.contains($0) }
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

  func selectionChanged(from last: PhotoSelection) {
    let now = model.selection
    refill { now.photos.contains($0) != last.photos.contains($0) }
  }

  private func refill(where changed: (Int) -> Bool) {
    let photos = model.library.list.photos
    for item in strip.visibleItems() {
      guard let path = strip.indexPath(for: item), photos.indices.contains(path.item), let cell = item as? PhotoCell else { continue }
      if changed(photos[path.item].id) { fill(cell, path.item) }
    }
  }

  /// a thumbnail came, or the photo is or was the one in the window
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
    cell.show(photo, model.thumbnails.thumbnail(of: photo.id, pixels: pixels), isSelected: model.selection.photos.contains(photo.id), isCurrent: photo.id == model.photo,
              isTarget: target == photo.id, menu: { [weak self] in self?.menu(of: photo.id) }) { [weak model] in
      model?.click(photo)
    }
  }

  /// the photo whose context menu is open, if it is not selected
  private var target: Int?

  private func menu(of photo: Int) -> NSMenu? {
    model.menu(of: photo) { [weak self] isOpen in
      self?.target = isOpen ? photo : nil
      self?.refresh(photo)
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
  var onPress: ((Int, NSEvent) -> Void)?
  var dragger: PhotoDragger?

  override var acceptsFirstResponder: Bool { true }

  // AppKit makes it as narrow as the panel each time that is resized, and as
  // wide as its cells again later, in the inspector's animation when there
  // is one: meanwhile it scrolled back to its start
  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(NSSize(width: max(size.width, collectionViewLayout?.collectionViewContentSize.width ?? 0), height: size.height))
  }

  // as it is pressed, as in Lightroom, but for one of several selected
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    if let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) { onPress?(path.item, event) }
  }
  override func mouseDragged(with event: NSEvent) { dragger?.drag(event, in: self) }
  override func mouseUp(with event: NSEvent) { dragger?.letGo() }

  // the arrow keys step through the photos wherever the window has no other
  // use for them (LeftoverKeys). straight there: the window, while it is the
  // active one, takes them from a focused view and does nothing. the rest go
  // by the window, which asks the menus for a plain letter
  override func keyDown(with event: NSEvent) {
    let isArrow = (123...126).contains(event.keyCode) && event.heldKeys.isEmpty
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

/// a photo in the strip: its thumbnail in a square, with its marks on it
final class PhotoCell: NSCollectionViewItem {
  /// for test scripts: what it draws
  var drawn: (marks: PhotoMarks, image: CGImage?, selected: ThumbnailCellView.Selected, isDimmed: Bool)? { (view as? PhotoCellView)?.drawn }
  var isTarget: Bool { (view as? ThumbnailCellView)?.isTarget == true }
  static let id = NSUserInterfaceItemIdentifier("photo")

  override func loadView() { view = PhotoCellView() }

  func show(_ photo: LibraryPhoto, _ thumbnail: Thumbnail?, isSelected: Bool, isCurrent: Bool, isTarget: Bool, menu: @escaping () -> NSMenu?, open: @escaping () -> Void) {
    (view as? PhotoCellView)?.show(photo, thumbnail, isCurrent ? .current : isSelected ? .beside : .no, isTarget: isTarget, menu: menu, open: open)
  }
}

private final class PhotoCellView: ThumbnailCellView {
  var drawn: (marks: PhotoMarks, image: CGImage?, selected: Selected, isDimmed: Bool) { (marks, image, selected, isDimmed) }

  init() {
    super.init(problem: .title3)
    layer?.cornerRadius = 6
    ring.cornerRadius = 6
    ring.borderWidth = 2
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

  override func layout() {
    super.layout()
    let m = FilmstripLayout.margin
    picture.frame = bounds.insetBy(dx: m, dy: m)
    problem.frame = picture.frame
    ring.frame = bounds
    placeMarks(side: picture.frame.width)
  }

  override func updateLayer() {
    super.updateLayer()
    // the ground tells the others apart from the rest. in the grid a photo has none
    ring.isHidden = selected != .current && !isTarget
    layer?.backgroundColor = selected != .no ? NSColor.weakerAccent(ground: true).cgColor : .clear
  }
}
