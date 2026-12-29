import AppKit
import DarktableKit
import SwiftUI

/// photos dragged from the grid or the filmstrip: onto an album, or out of the
/// window, where each is its original file, to be copied. each view has one
@MainActor final class PhotoDragger: NSObject, NSDraggingSource {
  /// a photo without a file has this too, and can go into an album
  static let type = NSPasteboard.PasteboardType("local.darktable.photo")
  /// how far a press moves before it is a drag
  private static let distance = 4.0
  /// the picture's longer side: a large cell would cover the album
  private static let side = 128.0
  /// from the pointer to the top left corner of a single picture: more than half a row of the sidebar
  private static let offset = CGSize(width: 8, height: 16)

  private struct Press {
    let press: PhotoPress
    let event: NSEvent
    /// once it is let go
    let select: (() -> Void)?
    var isDrag = false
  }
  private var pressed: Press?
  private let model: EditorModel
  private let goBack: (PhotoSelection) -> Void
  /// for test scripts: instead of a real drag, which follows the user's pointer
  static var begins: ((PhotoDragger, [NSDraggingItem], NSView) -> Void)?

  /// `goBack` selects what was before a press
  init(_ model: EditorModel, goBack: @escaping (PhotoSelection) -> Void) { (self.model, self.goBack) = (model, goBack) }

  /// `select`: what the press does, now or as it is let go
  func press(on photo: Int, _ event: NSEvent, select: @escaping () -> Void) {
    let press = PhotoPress(on: photo, model.selection, hasKeys: !event.modifierFlags.isDisjoint(with: [.command, .shift]))
    pressed = Press(press: press, event: event, select: press.waits ? select : nil)
    if !press.waits { select() }
  }

  func drag(_ event: NSEvent, in view: NSView) {
    guard let last = pressed, !last.isDrag else { return }
    let from = last.event.locationInWindow, to = event.locationInWindow
    guard hypot(to.x - from.x, to.y - from.y) >= Self.distance else { return }
    pressed?.isDrag = true
    let now = last.press.dragged(from: model.selection)
    let photos = now.photos.contains(last.press.photo) ? model.library.list.inOrder(now.photos) : [last.press.photo]
    Task { [weak self, weak view] in
      // the library and the disk are asked on a worker
      guard let files = await self?.model.finder.each(of: photos), let self, let view, pressed?.event === last.event else { return }
      // let go, and not told yet: the drag would end where the pointer is
      guard Self.begins != nil || NSEvent.pressedMouseButtons & 1 != 0 else { return }
      begin(last, files, in: view)
    }
  }

  func letGo() {
    let last = pressed
    pressed = nil
    last?.select?()
  }

  private func begin(_ last: Press, _ files: [Int: String], in view: NSView) {
    // it gets no release
    pressed = nil
    let photo = last.press.photo
    goBack(last.press.dragged(from: model.selection))
    let photos = model.targets(model.selection.photos.contains(photo) ? nil : photo)
    model.dragged = photos
    let at = view.convert(last.event.locationInWindow, from: nil)
    // the one pressed on top
    let items = ([photo] + photos.filter { $0 != photo }).map { item($0, files[$0], at) }
    if items.count == 1, let item = items.first {
      // below the pointer: over it, the picture hid the album's name. a pile is there by itself
      let size = item.draggingFrame.size, down = Self.offset.height
      item.draggingFrame.origin = NSPoint(x: at.x + Self.offset.width, y: view.isFlipped ? at.y + down : at.y - down - size.height)
    }
    if let begins = Self.begins { return begins(self, items, view) }
    view.beginDraggingSession(with: items, event: last.event, source: self).draggingFormation = .pile
  }

  private func item(_ photo: Int, _ file: String?, _ at: NSPoint) -> NSDraggingItem {
    let written = NSPasteboardItem()
    written.setString(String(photo), forType: Self.type)
    if let file { written.setString(URL(filePath: file).absoluteString, forType: .fileURL) }
    let item = NSDraggingItem(pasteboardWriter: written)
    let image = model.thumbnails.thumbnail(of: photo, pixels: Int(Self.side * 2))?.image
    let size = image.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 1, height: 1)
    let scale = Self.side / max(size.width, size.height), width = size.width * scale, height = size.height * scale
    item.setDraggingFrame(NSRect(x: at.x - width / 2, y: at.y - height / 2, width: width, height: height),
                          contents: image ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil))
    return item
  }

  // a copy wherever it goes, whatever keys are held: the library keeps its file
  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
  func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }
  func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) { ended() }
  func ended() { model.dragged = nil }
}

/// behind an album's row: photos dragged onto it are added
struct AlbumDrop: NSViewRepresentable {
  let model: EditorModel
  let album: PhotoAlbum

  func makeNSView(context: Context) -> Area { Area() }
  func updateNSView(_ view: Area, context: Context) { (view.model, view.album) = (model, album) }

  final class Area: NSView {
    weak var model: EditorModel?
    var album: PhotoAlbum?

    init() {
      super.init(frame: .zero)
      registerForDraggedTypes([PhotoDragger.type])
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    // the clicks are the row's
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private let light = CALayer()
    /// in the shape of the list's selection, measured: the one the list draws
    /// for a target has square corners too, from edge to edge
    private(set) var isTarget = false {
      didSet {
        guard isTarget != oldValue else { return }
        light.removeFromSuperlayer()
        var view = superview
        while let next = view, !(next is NSTableRowView) { view = next.superview }
        guard isTarget, let row = view else { return }
        wantsLayer = true
        light.frame = convert(row.bounds.insetBy(dx: 10, dy: 0), from: row)
        light.cornerRadius = 8
        effectiveAppearance.performAsCurrentDrawingAppearance {
          light.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.3).cgColor
        }
        layer?.addSublayer(light)
      }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      guard let model, let album, model.canDrop(on: album) else { return [] }
      isTarget = true
      return .copy
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { isTarget = false }
    override func draggingEnded(_ sender: any NSDraggingInfo) { isTarget = false }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      guard let model, let album else { return false }
      return model.drop(on: album)
    }
  }
}
