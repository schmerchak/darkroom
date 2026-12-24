import AppKit
import DarktableKit
import SwiftUI

/// the library's photos in the photo's place: the grid, or what there is to
/// say without one
struct GridPanel: View {
  let model: EditorModel
  /// made as it is first shown, and kept
  @State private var made = false

  var body: some View {
    let shown = model.gridShown
    ZStack {
      if made || shown { PhotoGrid(model: model) }
      if shown { GridMessage(model: model) }
    }
    .opacity(shown ? 1 : 0)
    .allowsHitTesting(shown)
    .accessibilityHidden(!shown)
    .onChange(of: shown, initial: true) { if shown { made = true } }
  }
}

/// what an empty grid says
private struct GridMessage: View {
  let model: EditorModel

  var body: some View {
    let library = model.library
    if !library.isLoaded {
      // the window is up before darktable
      if model.starting { Text("Starting…").foregroundStyle(.readableSecondary) }
    } else if library.folders.isEmpty {
      if !model.adding.isRunning, !model.copying.isRunning {
        ContentUnavailableView {
          Label("No Photos", systemImage: "photo.on.rectangle")
        } description: {
          Text("Add a folder to see its photos here, or drag it to this window.").foregroundStyle(.readableSecondary)
        } actions: {
          Button("Add Folder…") { model.choose(.folder) }
        }
      }
    } else if library.list.photos.isEmpty {
      Text("No Photos").foregroundStyle(.readableSecondary)
    }
  }
}

private struct PhotoGrid: NSViewRepresentable {
  let model: EditorModel

  func makeNSView(context: Context) -> GridView { GridView(model) }
  func updateNSView(_ view: GridView, context: Context) {}
}

/// it follows the model by itself, as the filmstrip does
final class GridView: NSView, NSCollectionViewDataSource {
  private let model: EditorModel
  private let scroll = NSScrollView()
  let grid = GridCollectionView()
  private let cellsLayout = GridCellsLayout()
  private let box = NSView()
  /// what the cells show: the model's list may be another by the time it
  /// tells, or while a large one is laid out
  private var list = PhotoList()
  var layoutOfPhotos: PhotoGridLayout { cellsLayout.photos }
  /// counts the layouts asked for: a later one makes those before it void
  private var asked = 0
  /// laid out for a list this long, or longer, on a worker
  private static let many = 2000
  /// the photo that stays where it is as the layout changes, and how far
  /// down what is in sight its middle is: until the grid is scrolled
  private var held: (photo: Int, at: Double)?
  private var isPlacing = false
  /// what was last wanted of the thumbnails
  private var wanted: Range<Int>?
  /// where up and down go along
  private var column: Double?
  /// the grid is to have the keyboard once it is in the window
  private var focusWaits = false

  init(_ model: EditorModel) {
    self.model = model
    order = model.library.order
    super.init(frame: .zero)
    grid.owner = self
    grid.collectionViewLayout = cellsLayout
    grid.register(GridCell.self, forItemWithIdentifier: GridCell.id)
    grid.dataSource = self
    grid.backgroundColors = [.clear]
    grid.setAccessibilityLabel("Photos")
    scroll.documentView = grid
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    // one that takes room of its own would narrow the rows
    scroll.scrollerStyle = .overlay
    scroll.horizontalScrollElasticity = .none
    addSubview(scroll)
    box.wantsLayer = true
    box.layer?.borderWidth = 1
    box.isHidden = true
    grid.addSubview(box)
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                           object: scroll.contentView)
    model.grid = self
    arrange(model.library.list, .toTop)
    willShow()
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override var isFlipped: Bool { true }

  // MARK: laying out

  private var scale: Double { Double(window?.backingScaleFactor ?? 2) }

  /// the inspector is never beside the grid. while it slides out, the rows are
  /// already as wide as they will be: they would be divided anew at each step
  private var width: Double {
    guard let content = window?.contentView, bounds.width > 0 else { return bounds.width }
    return max(content.bounds.width - convert(bounds, to: content).minX, bounds.width)
  }
  private var metrics: PhotoGridLayout.Metrics {
    .init(style: model.gridStyle, width: width, rowHeight: model.gridHeight, scale: scale)
  }

  override func layout() {
    super.layout()
    let isOther = scroll.frame.height != bounds.height
    if scroll.frame != bounds { scroll.frame = bounds }
    guard model.gridShown else { return }
    if askedMetrics != metrics { return relayout() }
    if isOther, pending == nil { keepHeld() }
    want()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    needsLayout = true
    if focusWaits, window != nil { takeFocus() }
  }
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  /// what the cells are laid out for, or will be once that is done
  private var askedMetrics: PhotoGridLayout.Metrics?
  /// where the grid is scrolled to afterwards
  private enum Place { case held, toTop }
  /// a list on its way from the worker
  private var pending: (list: PhotoList, how: Place)?

  /// the same photos at another size
  private func relayout() {
    if let pending { return arrange(pending.list, pending.how) }
    let metrics = metrics, last = layoutOfPhotos
    askedMetrics = metrics
    asked += 1
    guard last.count > Self.many else { return place(last.with(metrics)) }
    make { last.with(metrics) } then: { $0.place($1) }
  }

  private func arrange(_ list: PhotoList, _ how: Place) {
    let metrics = metrics
    askedMetrics = metrics
    asked += 1
    guard list.photos.count > Self.many else {
      pending = nil
      return place(PhotoGridLayout(list.photos.map(\.aspect), metrics), of: list, how)
    }
    pending = (list, pending?.how == .toTop ? .toTop : how)
    make { PhotoGridLayout(list.photos.map(\.aspect), metrics) } then: { view, layout in
      guard let pending = view.pending else { return }
      view.pending = nil
      view.place(layout, of: pending.list, pending.how)
    }
  }

  private func make(_ layout: @escaping @Sendable () -> PhotoGridLayout, then: @escaping @MainActor (GridView, PhotoGridLayout) -> Void) {
    let mine = asked
    Task { [weak self] in
      let made = await Task.detached(priority: .userInitiated, operation: layout).value
      if let self, mine == asked { then(self, made) }
    }
  }

  /// no `list`: the photos are the same, in the same order
  private func place(_ layout: PhotoGridLayout, of list: PhotoList? = nil, _ how: Place = .held) {
    let was = scroll.contentView.bounds.minY, wasFirst = self.list.photos.first?.id
    if let list { self.list = list }
    cellsLayout.photos = layout
    wanted = nil
    column = nil
    isPlacing = true
    if list == nil { cellsLayout.invalidateLayout() } else { grid.reloadData() }
    // as high as its cells now, before anything scrolls
    grid.setFrameSize(NSSize(width: layout.metrics.width, height: layout.height))
    if how == .toTop {
      scroll(to: 0)
      held = nil
    } else if was <= 0, wasFirst == self.list.photos.first?.id {
      scroll(to: 0)
      // the selected one stays in sight all the same
      if let held, held.photo == model.gridSelection.current, let place = self.list.place(of: held.photo),
         layout.frame(of: place).maxY > bounds.height { keepHeld() }
    } else {
      keepHeld()
    }
    grid.layoutSubtreeIfNeeded()
    isPlacing = false
    if let photo = revealsOnce { reveal(photo) }
    if held == nil { hold() }
    want()
  }

  private func keepHeld() {
    guard let held, let place = list.place(of: held.photo) else { return scroll(to: scroll.contentView.bounds.minY) }
    let frame = layoutOfPhotos.frame(of: place)
    // in sight still, in a lower window
    let at = min(held.at, max(bounds.height - frame.height / 2 - PhotoGridLayout.gap, frame.height / 2 + PhotoGridLayout.gap))
    let wasPlacing = isPlacing
    isPlacing = true
    scroll(to: frame.midY - at)
    isPlacing = wasPlacing
  }

  private func scroll(to y: Double) {
    let most = max(layoutOfPhotos.height - scroll.contentView.bounds.height, 0)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: (min(max(y, 0), most) * scale).rounded() / scale))
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  /// the current photo if it is in sight, or else the first that is whole
  private func hold() {
    let visible = scroll.contentView.bounds, places = layoutOfPhotos.places(from: visible.minY, to: visible.maxY)
    let current = model.gridSelection.current.flatMap { list.place(of: $0) }.flatMap { places.contains($0) ? $0 : nil }
    guard let place = current ?? places.first(where: { layoutOfPhotos.frame(of: $0).minY >= visible.minY }) ?? places.first else {
      held = nil
      return
    }
    held = (list.photos[place].id, layoutOfPhotos.frame(of: place).midY - visible.minY)
  }

  /// photos that left the list, or are not in it yet, hold nothing
  private func holdStaying(in next: PhotoList) {
    if let held, next.place(of: held.photo) != nil { return }
    let visible = scroll.contentView.bounds
    held = layoutOfPhotos.places(from: visible.minY, to: visible.maxY).first { next.place(of: list.photos[$0].id) != nil }
      .map { (list.photos[$0].id, layoutOfPhotos.frame(of: $0).midY - visible.minY) }
  }

  @objc private func scrolled() {
    guard !isPlacing else { return }
    hold()
    want()
  }

  // MARK: following the model

  private var order: PhotoOrder
  /// the list changed while the grid was hidden
  private var stale: Place?

  func listChanged(_ change: LibraryBrowser.Change) {
    let next = model.library.list
    let sorts = order != model.library.order
    order = model.library.order
    guard model.gridShown else {
      stale = change == .source || stale == .toTop ? .toTop : .held
      return
    }
    switch change {
    case .source: arrange(next, .toTop)
    case .photos:
      // sorted another way, the top is the new first ones, unless a photo is
      // selected there
      let isTop = scroll.contentView.bounds.minY <= 0
      holdStaying(in: next)
      arrange(next, sorts && isTop && held?.photo != model.gridSelection.current ? .toTop : .held)
    case .marks(let photos):
      if pending == nil { list = next } else { pending!.list = next }
      for photo in photos { refresh(photo) }
    case .shapes(let photos):
      guard pending == nil else { return arrange(next, .held) }
      asked += 1
      list = next
      var layout = layoutOfPhotos
      layout.set(Dictionary(photos.compactMap { p in next.place(of: p).map { ($0, next.photos[$0].aspect) } }) { a, _ in a })
      place(layout)
      // a size asked for meanwhile
      askedMetrics = layout.metrics
      needsLayout = true
    }
  }

  func selectionChanged(from last: GridSelection) {
    let now = model.gridSelection
    guard now != last else { return }
    for item in grid.visibleItems() {
      guard let path = grid.indexPath(for: item), list.photos.indices.contains(path.item), let cell = item as? GridCell else { continue }
      let photo = list.photos[path.item].id
      if now.photos.contains(photo) != last.photos.contains(photo) || (now.current == photo) != (last.current == photo) { fill(cell, path.item) }
    }
  }

  /// a thumbnail came, or the marks are others
  func refresh(_ photo: Int) {
    guard let place = list.place(of: photo), let cell = grid.item(at: IndexPath(item: place, section: 0)) as? GridCell else { return }
    fill(cell, place)
  }

  /// a photo to be in sight once it is laid out
  private var revealsOnce: Int?

  func reveal(_ photo: Int) {
    guard pending == nil, bounds.height > 0, metrics == layoutOfPhotos.metrics, let place = list.place(of: photo) else {
      revealsOnce = photo
      return
    }
    revealsOnce = nil
    let now = scroll.contentView.bounds.minY
    let to = layoutOfPhotos.offset(showing: place, from: now, visible: bounds.height)
    if to != now { scroll(to: to) }
    held = (photo, layoutOfPhotos.frame(of: place).midY - scroll.contentView.bounds.minY)
  }

  func willShow() {
    needsLayout = true
    if let how = stale {
      stale = nil
      if how == .held { holdStaying(in: model.library.list) }
      arrange(model.library.list, how)
    }
    if let current = model.gridSelection.current { reveal(current) }
    wanted = nil
    want()
    takeFocus()
  }

  /// out of sight it wants none
  func hidden() {
    focusWaits = false
    wanted = nil
    model.thumbnails.want("grid", visible: [], pixels: 1)
  }

  private func takeFocus() {
    focusWaits = window == nil
    if let window, window.firstResponder !== grid { window.makeFirstResponder(grid) }
  }
  var hasFocus: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) == true }

  /// the thumbnails in sight, and those a screen further on and half a one
  /// back, each as large as its cell
  private func want() {
    guard model.gridShown, bounds.height > 0 else { return }
    let visible = scroll.contentView.bounds, layout = layoutOfPhotos
    let places = layout.places(from: visible.minY, to: visible.maxY)
    guard wanted != places else { return }
    wanted = places
    func sized(_ places: some Sequence<Int>) -> [(photo: Int, pixels: Int)] { places.map { (list.photos[$0].id, pixels(of: $0)) } }
    let around = layout.places(from: visible.minY - visible.height / 2, to: visible.maxY + visible.height)
    guard !places.isEmpty, around.lowerBound <= places.lowerBound, around.upperBound >= places.upperBound else {
      return model.thumbnails.want("grid", visible: [], pixels: 1)
    }
    model.thumbnails.want("grid", visible: sized(places),
                          near: sized(places.upperBound..<around.upperBound) + sized((around.lowerBound..<places.lowerBound).reversed()))
  }

  /// the picture's longer side as the cell shows it
  private func pixels(of place: Int) -> Int {
    let frame = layoutOfPhotos.frame(of: place)
    return Int(max(frame.width, frame.height) * scale)
  }

  // MARK: cells

  func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { list.photos.count }

  func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
    let cell = view.makeItem(withIdentifier: GridCell.id, for: path) as! GridCell
    fill(cell, path.item)
    return cell
  }

  private func fill(_ cell: GridCell, _ place: Int) {
    var photo = list.photos[place]
    // while a list is laid out, marks given are only in that one
    if let pending, let now = pending.list.place(of: photo.id) { photo = pending.list.photos[now] }
    let selection = model.gridSelection
    cell.show(photo, model.thumbnails.thumbnail(of: photo.id, pixels: pixels(of: place)),
              selected: selection.photos.contains(photo.id) ? (selection.current == photo.id ? .current : .beside) : .no) { [weak model] in
      model?.openInGrid(photo.id)
    }
  }

  // MARK: the mouse and the keyboard

  /// a rectangle being drawn: where it began, in the grid, and what was
  /// selected then, if that stays
  private var drawing: (from: NSPoint, start: GridSelection?, last: NSEvent)?
  private var autoscroll: Timer?

  fileprivate func press(_ event: NSEvent) {
    window?.makeFirstResponder(grid)
    column = nil
    let at = grid.convert(event.locationInWindow, from: nil), flags = event.modifierFlags
    var selection = model.gridSelection
    guard let place = layoutOfPhotos.place(at: at), list.photos.indices.contains(place) else {
      let adds = !flags.isDisjoint(with: [.command, .shift])
      drawing = (at, adds ? selection : nil, event)
      if !adds { model.select(GridSelection()) }
      return
    }
    let photo = list.photos[place].id
    if flags.contains(.shift) {
      selection.extend(to: photo, in: list)
    } else if flags.contains(.command) {
      selection.toggle(photo, in: list)
    } else if event.clickCount == 2, selection.current == photo {
      return model.openInGrid(photo)
    } else {
      selection.select(photo)
    }
    model.select(selection)
    hold()
  }

  fileprivate func drag(_ event: NSEvent) {
    guard drawing != nil else { return }
    drawing?.last = event
    draw()
    // past an edge it scrolls on, with the mouse held still too
    if autoscroll == nil {
      let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, let last = self.drawing?.last else { return }
          if self.grid.autoscroll(with: last) { self.draw() }
        }
      }
      RunLoop.main.add(timer, forMode: .common)
      autoscroll = timer
    }
  }

  private func draw() {
    guard let drawing else { return }
    let to = grid.convert(drawing.last.locationInWindow, from: nil), from = drawing.from
    let rect = NSRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
    box.frame = rect
    box.isHidden = false
    effectiveAppearance.performAsCurrentDrawingAppearance {
      box.layer?.borderColor = NSColor.secondaryLabelColor.cgColor
      box.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }
    box.layer?.zPosition = 1
    var selection = model.gridSelection
    selection.box(layoutOfPhotos.places(in: rect).map { list.photos[$0].id }, adding: drawing.start)
    model.select(selection)
  }

  fileprivate func letGo() {
    autoscroll?.invalidate()
    autoscroll = nil
    drawing = nil
    box.isHidden = true
  }

  /// a key press in the grid, wherever the focus is: true if it had a use
  func take(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    switch event.keyCode {
    case 123...126 where flags.subtracting(.shift).isEmpty: move(event.keyCode, extending: flags == .shift)
    case 36 where flags.isEmpty, 76 where flags.isEmpty: model.openInGrid(nil)
    // there is nothing it could end; taken all the same, or AppKit plays the
    // alert sound
    case 53 where flags.isEmpty: break
    // home, page up, end, page down
    case 115, 116, 119, 121:
      let visible = scroll.contentView.bounds, page = visible.height - 32
      scroll(to: [115: 0, 116: visible.minY - page, 119: .greatestFiniteMagnitude, 121: visible.minY + page][event.keyCode]!)
    default: return false
    }
    return true
  }

  func selectAllPhotos() {
    var selection = model.gridSelection
    selection.selectAll(of: list)
    model.select(selection)
  }

  private func move(_ key: UInt16, extending: Bool) {
    var selection = model.gridSelection
    let kept = column
    column = nil
    guard let from = selection.current, let place = list.place(of: from) else {
      // from none: the first in sight
      let visible = scroll.contentView.bounds, places = layoutOfPhotos.places(from: visible.minY, to: visible.maxY)
      guard let first = places.first(where: { layoutOfPhotos.frame(of: $0).minY >= visible.minY }) ?? places.first else { return }
      selection.select(list.photos[first].id)
      model.select(selection)
      return reveal(list.photos[first].id)
    }
    let to: Int?
    switch key {
    case 123, 124:
      let next = place + (key == 123 ? -1 : 1)
      to = list.photos.indices.contains(next) ? next : nil
    default:
      column = kept ?? layoutOfPhotos.frame(of: place).midX
      to = layoutOfPhotos.place(from: place, rows: key == 126 ? -1 : 1, x: column)
    }
    guard let to else { return reveal(from) }
    let photo = list.photos[to].id
    if extending { selection.extend(to: photo, in: list) } else { selection.select(photo) }
    model.select(selection)
    reveal(photo)
  }

  // MARK: for test scripts

  /// the cells in sight as they are drawn, in order
  var cells: [(photo: LibraryPhoto, cell: GridCell)] {
    // it keeps some ready beyond
    let visible = scroll.contentView.bounds
    return grid.visibleItems().filter { $0.view.frame.intersects(visible) }.compactMap { item in
      grid.indexPath(for: item).flatMap { path in (item as? GridCell).map { (path.item, $0) } }
    }.sorted { $0.0 < $1.0 }.map { (list.photos[$0.0], $0.1) }
  }
  var scrolledTo: Double {
    get { scroll.contentView.bounds.minY }
    set { scroll(to: newValue) }
  }
  var visibleHeight: Double { scroll.contentView.bounds.height }
  func layOutCells() { grid.layoutSubtreeIfNeeded() }
  var isLaidOut: Bool { pending == nil && layoutOfPhotos.metrics == metrics && stale == nil && list.photos.count == model.library.list.photos.count }
}

/// where PhotoGridLayout says
final class GridCellsLayout: NSCollectionViewLayout {
  var photos = PhotoGridLayout([], .init(width: 0, rowHeight: PhotoGridLayout.standard))

  override var collectionViewContentSize: NSSize { NSSize(width: photos.metrics.width, height: photos.height) }

  override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
    photos.frames(from: rect.minY, to: rect.maxY).map { attributes($0.place, $0.frame) }
  }
  override func layoutAttributesForItem(at path: IndexPath) -> NSCollectionViewLayoutAttributes? {
    path.item < photos.count ? attributes(path.item, photos.frame(of: path.item)) : nil
  }
  private func attributes(_ place: Int, _ frame: CGRect) -> NSCollectionViewLayoutAttributes {
    let attributes = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: place, section: 0))
    attributes.frame = frame
    return attributes
  }
  override func shouldInvalidateLayout(forBoundsChange bounds: NSRect) -> Bool { false }
}

final class GridCollectionView: NSCollectionView {
  fileprivate weak var owner: GridView?

  override var acceptsFirstResponder: Bool { true }

  // as StripCollectionView's: AppKit makes it as large as what is in sight
  // for a moment, which scrolled it back
  override func setFrameSize(_ size: NSSize) {
    let content = collectionViewLayout?.collectionViewContentSize ?? .zero
    super.setFrameSize(NSSize(width: max(size.width, content.width), height: max(size.height, content.height)))
  }

  override func mouseDown(with event: NSEvent) { owner?.press(event) }
  override func mouseDragged(with event: NSEvent) { owner?.drag(event) }
  override func mouseUp(with event: NSEvent) { owner?.letGo() }
  override func keyDown(with event: NSEvent) { if owner?.take(event) != true { nextResponder?.keyDown(with: event) } }
  override func selectAll(_ sender: Any?) { owner?.selectAllPhotos() }
}

final class GridCell: NSCollectionViewItem {
  enum Selected { case no, beside, current }
  static let id = NSUserInterfaceItemIdentifier("gridPhoto")
  /// for test scripts: what it draws
  var drawn: (marks: PhotoMarks, image: CGImage?, selected: Selected, isDimmed: Bool, hasProblem: Bool)? { (view as? GridCellView)?.drawn }

  override func loadView() { view = GridCellView() }

  func show(_ photo: LibraryPhoto, _ thumbnail: Thumbnail?, selected: Selected, open: @escaping () -> Void) {
    guard let view = view as? GridCellView else { return }
    view.show(thumbnail, photo.marks, selected)
    view.open = open
    view.toolTip = photo.name
    view.setAccessibilityLabel(photo.name)
    view.setAccessibilityValue(photo.marks.summary + (thumbnail?.state.note.map { ", \($0)" } ?? ""))
    view.setAccessibilitySelected(selected != .no)
  }
}

private final class GridCellView: NSView {
  private let picture = CALayer()
  private let ring = CALayer()
  private let problem = NSImageView()
  private let marksView = MarksView(.onPhoto)
  private var selected = GridCell.Selected.no
  var open: () -> Void = {}
  var drawn: (marks: PhotoMarks, image: CGImage?, selected: GridCell.Selected, isDimmed: Bool, hasProblem: Bool) {
    (marksView.marks, picture.contents.map { $0 as! CGImage }, selected, picture.opacity < 1, problem.image != nil)
  }

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    // the ring is around the photo
    layer?.masksToBounds = false
    picture.masksToBounds = true
    ring.borderWidth = 3
    // no animations: a cell is another photo's from one moment to the next
    let still = ["contents", "bounds", "position", "opacity", "backgroundColor", "borderColor", "hidden", "contentsGravity"]
    for each in [picture, ring] {
      each.actions = Dictionary(uniqueKeysWithValues: still.map { ($0, NSNull()) })
      layer?.addSublayer(each)
    }
    problem.contentTintColor = .secondaryLabelColor
    problem.symbolConfiguration = .init(textStyle: .title1)
    addSubview(problem)
    addSubview(marksView)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  // the grid gets the clicks
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func accessibilityPerformPress() -> Bool { open(); return true }

  func show(_ thumbnail: Thumbnail?, _ marks: PhotoMarks, _ selected: GridCell.Selected) {
    if picture.contents as! CGImage? !== thumbnail?.image {
      picture.contents = thumbnail?.image
      fit()
    }
    let symbol = thumbnail?.state.symbol
    picture.opacity = marks.flag == .reject || symbol != nil ? 0.3 : 1
    problem.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    if marksView.marks != marks {
      marksView.marks = marks
      needsLayout = true
    }
    if self.selected != selected || picture.backgroundColor == nil {
      self.selected = selected
      needsDisplay = true
    }
  }

  /// the cell's proportions are the picture's but for the rounding, whose
  /// pixel would show as an edge
  private func fit() {
    guard let image = picture.contents.map({ $0 as! CGImage }), bounds.height > 0 else { return }
    let ratio = Double(image.width) / Double(image.height) / (bounds.width / bounds.height)
    picture.contentsGravity = abs(ratio - 1) < 0.03 ? .resizeAspectFill : .resizeAspect
  }

  override func layout() {
    super.layout()
    picture.frame = bounds
    ring.frame = bounds.insetBy(dx: -ring.borderWidth, dy: -ring.borderWidth)
    problem.frame = bounds
    fit()
    let size = marksView.size(within: bounds.width - 8)
    marksView.frame = NSRect(x: 4, y: bounds.height - size.height - 4, width: size.width, height: size.height)
  }

  override func updateLayer() {
    picture.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    // neutral: the accent color beside a photo misleads the eye
    ring.borderColor = (selected == .current ? NSColor.labelColor : .secondaryLabelColor).cgColor
    ring.isHidden = selected == .no
  }
}
