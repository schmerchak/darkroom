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
  static let pieces = 4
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
        .onReceive(Self.typingUndone) { note in
          // Edit > Undo in the field: SwiftUI is not told that its text
          // changed, and what was undone would be stored
          guard focused, let editor = model.window?.firstResponder as? NSTextView,
                editor.undoManager === note.object as? UndoManager else { return }
          details.type(editor.string, in: field)
        }
        // changed by undo while it is typed in: the field editor takes the
        // new text for typing, as in a number's field (ValueField)
        .onChange(of: details.photo[field]) { focused = false }
    }
  }

  private static let typingUndone = NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange)
    .merge(with: NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange))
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
