import AppKit
import Combine
import DarktableKit
import SwiftUI

/// the Info pane: what is known of the photo, in Lightroom's order. set out
/// in the panels of the other panes, and as Adjust a stack
struct InfoPane: View {
  let model: EditorModel
  let fill: InspectorFill
  /// the panels, let in one a frame (InspectorFill)
  static let pieces = 5
  /// the rest, closed at first as in Lightroom. it stays open through the
  /// next photo
  @State private var showsMore = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 8) {
        if model.imageOpen, fill.info > 0 { panels(model.details.photo, fill.info) }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .onChange(of: fill.info) { model.paneMoved() }
  }

  @ViewBuilder private func panels(_ photo: PhotoInfo, _ shown: Int) -> some View {
    StackedSettingsPanel {
      SummaryCard(photo: photo)
      ForEach(photo.summary) { InfoRow(row: $0) }
    }
    if shown > 1 {
      StackedSettingsPanel {
        ForEach(PhotoInfo.Field.allCases, id: \.self) { TextRow(model: model, field: $0) }
      }
    }
    if shown > 2 {
      StackedSettingsPanel { ForEach(photo.file()) { InfoRow(row: $0) } }
    }
    if shown > 3 {
      StackedSettingsPanel { TagsRow(model: model) }
    }
    if shown > 4 {
      TitledPanel(isExpanded: showsMore) {
        DisclosureTitle(title: "More", isExpanded: $showsMore, titlesPanel: true) {}
      } content: {
        ForEach(photo.more()) { InfoRow(row: $0) }
      }
    }
  }
}

/// the camera, the lens, and the file's size and type
private struct SummaryCard: View {
  let photo: PhotoInfo

  var body: some View {
    let sizes = [photo.pixels, photo.fileSize].compactMap { $0 }
    VStack(alignment: .leading, spacing: 4) {
      if let camera = photo.camera { Text(camera).bold() }
      if let lens = photo.lens { Text(lens) }
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(sizes.joined(separator: "  "))
          .monospacedDigit()
          .foregroundStyle(.readableSecondary)
        Spacer(minLength: 0)
        if !photo.fileType.isEmpty {
          Text(photo.fileType)
            .font(.caption)
            .foregroundStyle(.readableSecondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.readableTertiary) }
            .fixedSize()
            .accessibilityLabel("\(photo.fileType) file")
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Undo or Redo in a field: SwiftUI is not told that its text changed, and
/// what was undone would be stored
@MainActor private let typingUndone = NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange)
  .merge(with: NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange))

private extension EditorModel {
  /// the text of the field being typed in, if the undo was its own
  func typedText(undoneBy note: Notification) -> String? {
    guard let editor = window?.firstResponder as? NSTextView, editor.undoManager === note.object as? UndoManager
    else { return nil }
    return editor.string
  }
}

/// a text to type, under its name. it is stored as the field is left, or
/// on Return, which leaves it: plain keys are the app's again. Esc takes
/// back what was typed. a caption's line breaks are typed with Option-Return
private struct TextRow: View {
  let model: EditorModel
  let field: PhotoInfo.Field
  @FocusState private var focused: Bool

  private var details: PhotoDetails { model.details }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(field.name)
        .foregroundStyle(.readableSecondary)
        .accessibilityHidden(true)
      TextField(field.name, text: Binding(get: { details.text(field) }, set: { details.type($0, in: field) }),
                prompt: Text(""), axis: field == .caption ? .vertical : .horizontal)
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel(field.name)
        .focused($focused)
        .onSubmit { focused = false }
        .onExitCommand {
          details.revert(field)
          focused = false
        }
        .onChange(of: focused) { if !focused { details.commit(field) } }
        .onReceive(typingUndone) { note in
          if focused, let text = model.typedText(undoneBy: note) { details.type(text, in: field) }
        }
        // changed by undo while it is typed in: the field editor takes the
        // new text for typing, as in a number's field (ValueField)
        .onChange(of: details.photo[field]) { focused = false }
    }
  }
}

/// the photo's tags, each with a button to take it off, and a field to add
/// one, completed from the library's. Return adds it and stays for the
/// next; left with a tag in it, the field adds it too, as a token field
private struct TagsRow: View {
  let model: EditorModel
  @FocusState private var focused: Bool

  var body: some View {
    @Bindable var details = model.details
    VStack(alignment: .leading, spacing: 4) {
      Text("Tags")
        .foregroundStyle(.readableSecondary)
        .accessibilityHidden(true)
      if !details.photo.tags.isEmpty {
        TagFlow(spacing: 4) {
          ForEach(details.photo.tags, id: \.self) { tag in
            TagToken(tag: tag) { details.remove(tag: tag) }
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tags")
        .padding(.bottom, 4)
      }
      TextField("Add tag", text: $details.typedTag, prompt: Text("Add tag"))
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .help("Separate tags with commas, and the levels of a tag with |")
        .textInputSuggestions {
          ForEach(details.tagCompletions, id: \.self) { tag in
            Text(Tag.shown(tag)).textInputCompletion(tag)
          }
        }
        .focused($focused)
        .onSubmit {
          if details.typedTag.isEmpty { focused = false } else { details.addTypedTags() }
        }
        .onExitCommand {
          details.typedTag = ""
          focused = false
        }
        .onReceive(typingUndone) { note in
          if focused, let text = model.typedText(undoneBy: note) { details.typedTag = text }
        }
        .onChange(of: focused) { if !focused { details.addTypedTags() } }
    }
  }
}

private struct TagToken: View {
  let tag: String
  let remove: () -> Void

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Text(Tag.shown(tag))
      Button(action: remove) {
        Image(systemName: "xmark")
          .font(.system(size: 8, weight: .semibold))
          .foregroundStyle(.readableSecondary)
          // the click's target, past the glyph
          .frame(width: 16, height: 16)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .help("Remove Tag")
      .accessibilityLabel("Remove \(Tag.shown(tag))")
    }
    .padding(.leading, 8)
    .padding(.trailing, 4)
    .padding(.vertical, 2)
    .background(.quaternary, in: .rect(cornerRadius: 10))
  }
}

/// lines of views, each line as full as it gets
private struct TagFlow: Layout {
  let spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let placed = place(subviews, width: proposal.width ?? .infinity)
    return CGSize(width: placed.map(\.maxX).max() ?? 0, height: placed.map(\.maxY).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (view, r) in zip(subviews, place(subviews, width: bounds.width)) {
      view.place(at: CGPoint(x: bounds.minX + r.minX, y: bounds.minY + r.minY), proposal: ProposedViewSize(r.size))
    }
  }

  private func place(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
    var at = CGPoint.zero, line: CGFloat = 0
    return subviews.map { view in
      var size = view.sizeThatFits(.unspecified)
      // wider than a line: it wraps its text
      if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
      if at.x > 0, at.x + size.width > width {
        at = CGPoint(x: 0, y: at.y + line + spacing)
        line = 0
      }
      defer {
        at.x += size.width + spacing
        line = max(line, size.height)
      }
      return CGRect(origin: at, size: size)
    }
  }
}

/// a label and its value, on one line where they fit, or else the value
/// below, whole: a file's or a lens's name is not cut off
private struct InfoRow: View {
  let row: PhotoInfo.Row

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        label.lineLimit(1)
        Spacer(minLength: 0)
        value.lineLimit(1)
      }
      VStack(alignment: .leading, spacing: 4) {
        label
        value
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .combine)
    .contextMenu {
      Button("Copy") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(row.value, forType: .string)
      }
    }
  }

  private var label: some View { Text(row.label).foregroundStyle(.readableSecondary) }
  private var value: some View { Text(row.value).monospacedDigit() }
}
