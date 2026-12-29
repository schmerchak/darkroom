import AppKit
import DarktableKit
import SwiftUI

/// the name of an album that is typed in its row: of a new one, or another name
struct AlbumNaming: Equatable {
  /// a field that goes tells late that it lost the focus: the next one may be
  /// there by then
  let id = UUID()
  /// nil: a new one, with these photos
  let album: PhotoAlbum?
  var photos: [Int] = []
  /// what the field starts with
  let name: String
}

struct AlbumRow: View {
  let model: EditorModel
  let album: PhotoAlbum

  var body: some View {
    Group {
      if let naming = model.naming, naming.album?.id == album.id {
        AlbumNameField(model: model, naming: naming.id, name: naming.name).id(naming.id)
      } else {
        Label(album.name, systemImage: PhotoSource.album(album.id).symbol)
          .lineLimit(1)
          .badge(album.count)
          .contextMenu {
            Button("Rename Album") { model.rename(album) }
            Button("Delete Album") { model.albums.delete(album) }
          }
      }
    }
    .tag(PhotoSource.album(album.id))
  }
}

/// Return or a click elsewhere takes the name, as in the Finder, and Esc leaves
/// all as it was
struct AlbumNameField: View {
  let model: EditorModel
  let naming: UUID
  @State var name: String
  @FocusState private var isFocused: Bool

  var body: some View {
    Label {
      TextField("Album Name", text: $name)
        .labelsHidden()
        .focused($isFocused)
        .onSubmit { end(name) }
        .onExitCommand { end(nil) }
        .onChange(of: isFocused) { if !isFocused { end(name) } }
    } icon: {
      Image(systemName: PhotoSource.album(0).symbol)
    }
    .onAppear { isFocused = true }
    // its section was collapsed
    .onDisappear { end(name) }
  }

  private func end(_ name: String?) {
    if model.naming?.id == naming { model.endNaming(name) }
  }
}

/// the section's name, and a button for a new album beside the system's that
/// collapses it. both show only with the pointer in the row, as in Mail.
/// while the system's shows, the list makes the header 23
/// points narrower: the header goes by the row, which stays as wide, so that
/// the button does not move
struct AlbumsHeader: View {
  /// from the row's end: the system's button is there from 10 points to 25
  private static let end = 28.5
  /// what it has as long as the button does not show
  private static let usualEnd = 2.0
  let model: EditorModel
  /// from the header's start to the row's end, once it is in the list
  @State private var room: CGFloat?

  var body: some View {
    HStack {
      Text("Albums")
      Spacer()
      NewAlbumButton(model: model) { room = $0 }
    }
    .padding(.trailing, room == nil ? Self.end - Self.usualEnd : 0)
    .frame(width: room.map { max(0, $0 - Self.end) }, alignment: .leading)
  }
}

private struct NewAlbumButton: View {
  let model: EditorModel
  let onRoom: (CGFloat) -> Void
  @State private var isHovered = false
  @FocusState private var isFocused: Bool

  var body: some View {
    let title = PhotoAlbums.newTitle(model.severalSelected ?? 0)
    Button { model.newAlbum() } label: {
      Image(systemName: "rectangle.stack.badge.plus")
        .opacity(isHovered || isFocused ? 1 : 0)
        .frame(width: 22, height: 20).contentShape(.rect)
    }
      .buttonStyle(.borderless)
      .focused($isFocused)
      .disabled(!model.library.isLoaded)
      .help(title)
      .accessibilityHidden(true)
      .background(HeaderButton(title: title, isEnabled: model.library.isLoaded, onRoom: onRoom, onHover: { isHovered = $0 }) { model.newAlbum() })
      // the row stays as high as its text makes it, which is 19: all of that is
      // the button's
      .padding(.vertical, -2)
  }
}

/// a button in a section's header, for VoiceOver: the list makes one heading of
/// all the SwiftUI views in there, so it is told of beside that
private struct HeaderButton: NSViewRepresentable {
  let title: String
  let isEnabled: Bool
  /// from the header's start to the end of its row, now and as that changes
  let onRoom: (CGFloat) -> Void
  /// whether the pointer is in the row
  let onHover: (Bool) -> Void
  let press: () -> Void

  func makeNSView(context: Context) -> Place { Place() }
  func updateNSView(_ view: Place, context: Context) {
    view.button.setAccessibilityLabel(title)
    view.button.setAccessibilityEnabled(isEnabled)
    view.button.press = press
    view.onRoom = onRoom
    view.onHover = onHover
  }

  final class Place: NSView {
    let button = Button()
    var onRoom: (CGFloat) -> Void = { _ in }
    var onHover: (Bool) -> Void = { _ in }
    private weak var row: NSTableRowView?
    /// of the row, since the header ends before the system's button
    private var tracking: NSTrackingArea?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      button.view = self
      // once the row is whole: before, the list leaves it out
      if window != nil { DispatchQueue.main.async { [weak self] in self?.tell() } }
    }

    private func tell() {
      var cell = superview
      while let view = cell, !(view is NSTableCellView) { cell = view.superview }
      guard let cell else { return }
      button.setAccessibilityParent(cell)
      cell.setAccessibilityChildren(cell.subviews + [button])
      follow(cell)
    }

    private func follow(_ cell: NSView) {
      guard let next = cell.superview as? NSTableRowView else { return }
      if next !== row {
        NotificationCenter.default.removeObserver(self)
        if let tracking { row?.removeTrackingArea(tracking) }
        row = next
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        next.addTrackingArea(area)
        tracking = area
        next.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(measure), name: NSView.frameDidChangeNotification, object: next)
      }
      measure()
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }

    @objc private func measure() {
      var cell = superview
      while let view = cell, view.superview !== row { cell = view.superview }
      if let cell, let row { onRoom(row.bounds.maxX - cell.frame.minX) }
    }
  }

  final class Button: NSAccessibilityElement {
    weak var view: NSView?
    var press: () -> Void = {}

    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityFrame() -> NSRect {
      guard let view, let window = view.window else { return .zero }
      return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
    override func accessibilityPerformPress() -> Bool {
      press()
      return true
    }
  }
}

/// in the File menu. a view of its own, as DeselectItem
struct NewAlbumItem: View {
  let model: EditorModel

  var body: some View {
    Button(PhotoAlbums.newTitle(model.severalSelected ?? 0)) { model.newAlbum() }
      .disabled(!model.library.isLoaded)
  }
}

/// under it: what an album's row has in its context menu, for the one chosen in
/// the sidebar
struct ShownAlbumItems: View {
  let model: EditorModel

  var body: some View {
    let album = model.shownAlbum
    Group {
      Button("Rename Album") { if let album { model.rename(album) } }
      Button("Delete Album") { if let album { model.albums.delete(album) } }
    }
    // a name being typed is not lost to another
    .disabled(album == nil || model.naming != nil)
  }
}

/// in the Image menu, for what is selected
struct AlbumCommandItems: View {
  let model: EditorModel

  var body: some View {
    Menu("Add to Album") { AddToAlbumItems(model: model, only: nil) }
      .disabled(!model.canRemove)
    Button(PhotoAlbums.removeTitle(model.severalSelected ?? 1)) { model.removeFromAlbum() }
      .keyboardShortcut(.removeFromAlbum)
      .disabled(model.shownAlbum == nil || !model.canRemove)
  }
}

/// `only` as in EditorModel.targets
struct AddToAlbumItems: View {
  let model: EditorModel
  let only: Int?

  var body: some View {
    Button("New Album…") { model.newAlbum(withOne: true, only) }
    if !model.library.albums.isEmpty { Divider() }
    ForEach(model.library.albums) { album in
      Button(album.name) { model.add(to: album, only) }
    }
  }
}

/// sidecars that take a while, and what did not go as asked, as RemovingNote
struct AlbumsNote: View {
  let albums: PhotoAlbums

  var body: some View {
    Group {
      if let progress = albums.progress {
        CornerNote {
          NoteProgress(progress.summary, done: progress.done, total: progress.total)
        }
      } else if let trouble = albums.trouble {
        CornerNote {
          NoteText(trouble)
          CloseButton { albums.dismissTrouble() }
        }
      }
    }
    .motion(value: albums.progress == nil)
    .motion(value: albums.trouble)
  }
}

extension EditorModel {
  /// the one whose photos are listed
  var shownAlbum: PhotoAlbum? { library.album(library.selection) }

  /// its name is typed in the sidebar, and then it is made. with the photos
  /// selected if they are several, or `withOne` too: a single one is selected
  /// most of the time, and says nothing. `only` as in `targets`
  func newAlbum(withOne: Bool = false, _ only: Int? = nil) {
    guard library.isLoaded, window?.attachedSheet == nil else { return }
    showAlbums()
    let photos = (only.map(isTarget) ?? canRemove) && (withOne || severalSelected != nil) ? targets(only) : []
    naming = AlbumNaming(album: nil, photos: photos, name: PhotoAlbum.newName(beside: library.albums))
  }

  func rename(_ album: PhotoAlbum) {
    guard window?.attachedSheet == nil else { return }
    showAlbums()
    naming = AlbumNaming(album: album, name: album.name)
  }

  /// a name is typed in its row
  private func showAlbums() {
    if !chrome.sidebarPresented { toggleSidebar() }
    setOpen(.albums, true)
  }

  /// nil: it stays as it was
  func endNaming(_ name: String?) {
    guard let naming else { return }
    self.naming = nil
    guard let name else { return }
    if let album = naming.album { albums.rename(album, to: name) } else { admission(naming.photos) { [albums] in albums.make(name, with: $0) } }
  }

  func add(to album: PhotoAlbum, _ only: Int? = nil) {
    guard only.map(isTarget) ?? canRemove, window?.attachedSheet == nil else { return }
    admission(targets(only)) { [albums] in albums.add($0, to: album) }
  }

  /// not from the library
  func removeFromAlbum(_ only: Int? = nil) {
    guard let shownAlbum, only.map(isTarget) ?? canRemove, window?.attachedSheet == nil else { return }
    // the item's key, from a control that had no use for it, or another window.
    // not Return, which chooses the item in the open menu
    if let event = NSApp.currentEvent, event.type == .keyDown, AppDelegate.deleteKeys.contains(event.keyCode),
       event.window !== window || AppDelegate.usesArrows(window?.firstResponder) { return }
    endTyping()
    albums.remove(targets(only), from: shownAlbum)
  }
}
