import Foundation
import Observation

/// the open photo's metadata as the Info pane shows and edits it. a text
/// being typed is kept here and not in its field, so that it can be stored
/// with the photo it was typed for, whatever takes the field away: another
/// photo, another mode, quitting. each change is a step of undo, and is
/// written off the main thread (MetadataWriter)
@MainActor @Observable
public final class PhotoDetails {
  public private(set) var photo = PhotoInfo()
  /// texts typed and not stored yet
  private var drafts: [PhotoInfo.Field: String] = [:]
  /// the tag being typed, or several with commas between them
  public var typedTag = ""
  /// the library's tags, the most used first, to complete a typed one from
  public var libraryTags: [String] = []
  /// drafts written before they were done (saveDrafts)
  @ObservationIgnored private var ahead: Set<PhotoInfo.Field> = []
  @ObservationIgnored private var writer: MetadataWriter?
  /// the window's
  @ObservationIgnored public weak var undoManager: UndoManager?

  public init() {}

  /// another photo is open. returns the last one's writer, which may still
  /// have something to write
  public func open(_ photo: PhotoInfo, writer: MetadataWriter) -> MetadataWriter? {
    commit()
    undoManager?.forget(self)
    defer { self.writer = writer }
    self.photo = photo
    typedTag = ""
    return self.writer
  }

  /// the photo is left, and the next one's info not read yet: this one's stays
  /// and takes no change. returns its writer, as open(_:writer:)
  public func close() -> MetadataWriter? {
    commit()
    undoManager?.forget(self)
    defer { writer = nil }
    return writer
  }

  /// what a field shows: the text being typed, or the photo's
  public func text(_ field: PhotoInfo.Field) -> String { drafts[field] ?? photo[field] }

  public func type(_ text: String, in field: PhotoInfo.Field) {
    // a field also tells its text when it is left untouched
    if writer != nil, text != self.text(field) { drafts[field] = text }
  }

  /// the field was left, or Return pressed: what was typed is stored
  public func commit(_ field: PhotoInfo.Field) {
    guard let draft = drafts.removeValue(forKey: field) else { return }
    let was = ahead.remove(field) != nil
    let text = field.cleaned(draft)
    if draft != photo[field], text != photo[field] {
      change(.text(field, text), field.name)
    } else if was {
      writer?.set(.text(field, photo[field]))
    }
  }

  /// everything typed so far is stored
  public func commit() {
    for field in PhotoInfo.Field.allCases { commit(field) }
    addTypedTags()
  }

  /// the typed tags are the photo's, but for those it has
  public func addTypedTags() {
    let typed = typedTag
    // between two photos nothing takes it
    guard !typed.isEmpty, writer != nil else { return }
    typedTag = ""
    for tag in Tag.parse(typed, known: photo.tags + libraryTags) where !photo.tags.contains(tag) {
      change(.tag(tag, attached: true), "Add Tag")
      if !libraryTags.contains(tag) { libraryTags.append(tag) }
    }
  }

  public func remove(tag: String) {
    if photo.tags.contains(tag) { change(.tag(tag, attached: false), "Remove Tag") }
  }

  /// what the typed tag may be completed to
  public var tagCompletions: [String] {
    Tag.completions(of: typedTag, known: libraryTags, attached: photo.tags)
  }

  /// Esc: the photo's text again
  public func revert(_ field: PhotoInfo.Field) {
    guard drafts.removeValue(forKey: field) != nil else { return }
    if ahead.remove(field) != nil { writer?.set(.text(field, photo[field])) }
  }

  /// writes what is being typed and lets the typing go on, as the app is
  /// left: no step of undo yet. not a tag: half a word would stay among the
  /// library's
  public func saveDrafts() {
    for (field, draft) in drafts {
      ahead.insert(field)
      writer?.set(.text(field, field.cleaned(draft)))
    }
  }

  /// stores everything typed and returns once it is written: to quit
  public func finish() {
    commit()
    writer?.flush()
  }

  /// the same off the main thread, for what reads the library: false if it
  /// could not be written
  public func finished() async -> Bool {
    commit()
    guard let writer else { return true }
    return await Task.detached { writer.flushToLibrary() }.value
  }

  private func change(_ change: MetadataChange, _ name: String) {
    guard let writer else { return }
    let back: MetadataChange
    switch change {
    case .text(let field, let text):
      back = .text(field, photo[field])
      drafts[field] = nil
      ahead.remove(field)
      photo[field] = text
    case .tag(let tag, let attached):
      back = .tag(tag, attached: !attached)
      photo.setTag(tag, attached: attached)
    }
    writer.set(change)
    guard let undoManager else { return }
    // as EditUndo's steps
    let group = !undoManager.groupsByEvent && !undoManager.isUndoing && !undoManager.isRedoing
    if group { undoManager.beginUndoGrouping() }
    undoManager.registerUndo(withTarget: self) { target in
      MainActor.assumeIsolated { target.change(back, name) }
    }
    undoManager.setActionName(name)
    if group { undoManager.endUndoGrouping() }
  }
}
