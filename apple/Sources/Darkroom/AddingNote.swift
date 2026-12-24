import DarktableKit
import SwiftUI

/// photos being added to the library, and then what came of it, over the
/// canvas's corner: the edit goes on meanwhile
struct AddingNote: View {
  let model: EditorModel

  var body: some View {
    let adding = model.adding
    Group {
      switch adding.phase {
      case .idle: EmptyView()
      case .running(let done, let found, let isLooking):
        CornerNote {
          if isLooking || found == 0 {
            ProgressView().controlSize(.small)
            Text("Looking for photos…")
          } else {
            ProgressView(value: Double(done), total: Double(found)) {
              Text("Adding \(min(done + 1, found)) of \(found)…").monospacedDigit()
            }
            .frame(width: 180)
          }
          StopButton(title: "Cancel", help: "Stop adding. Photos already added stay.") { adding.cancel() }
        }
      case .finished(let report):
        CornerNote {
          Text(report.summary)
          if !report.failures.isEmpty { FailuresButton(failures: report.failures) }
          if let source = report.source, source != model.library.selection { Button("Show") { model.show(source) } }
          CloseButton { adding.dismissNote() }
        }
      }
    }
    // not each count: animated, they kept the main thread drawing
    .animation(.default, value: adding.isRunning)
    .animation(.default, value: adding.phase == .idle)
  }
}

extension AddReport {
  /// "312 photos added. 5 were already in the library. 2 couldn’t be added."
  var summary: String {
    var parts: [String] = []
    if isCanceled { parts.append("Canceled.") }
    if added.isEmpty && known.isEmpty && failures.isEmpty {
      if !isCanceled { parts.append("No photos found.") }
      return parts.joined(separator: " ")
    }
    if !added.isEmpty || known.isEmpty && failures.isEmpty { parts.append("\(added.count.photos) added.") }
    if !known.isEmpty {
      parts.append(known.count == 1 ? "1 was already in the library." : "\(known.count) were already in the library.")
    }
    if !failures.isEmpty { parts.append("\(failures.count) couldn’t be added.") }
    return parts.joined(separator: " ")
  }
}

extension Int {
  /// "1 photo", "312 photos"
  var photos: String { self == 1 ? "1 photo" : "\(formatted()) photos" }
  var files: String { self == 1 ? "1 file" : "\(formatted()) files" }
}

/// the names of what failed, and why
struct FailuresButton: View {
  var title = "Details"
  let failures: [FileFailure]
  @State private var isShown = false

  var body: some View {
    Button(title) { isShown = true }
      .popover(isPresented: $isShown) {
        // by place: a file can be there twice, for the Mac and the backup
        List(Array(failures.enumerated()), id: \.offset) { _, failure in
          VStack(alignment: .leading) {
            Text(failure.name).lineLimit(1).truncationMode(.middle)
            Text(failure.reason).font(.callout).foregroundStyle(.secondary)
          }
          .textSelection(.enabled)
          .help(failure.path)
        }
        .frame(width: 320, height: min(CGFloat(failures.count) * 48 + 24, 320))
      }
  }
}

struct StopButton: View {
  let title: String
  let help: String
  let stop: () -> Void

  var body: some View {
    Button(title, systemImage: "xmark.circle.fill", action: stop)
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .help(help)
  }
}

struct CloseButton: View {
  let close: () -> Void

  var body: some View {
    Button("Close", systemImage: "xmark", action: close)
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .help("Close")
  }
}
