import DarktableKit
import SwiftUI

/// the newest, on the title bar beside the button. it has no buttons, which would
/// go from under the pointer with it: a click opens the history, at this one
struct ToastView: View {
  let all: Notifications
  let entry: Notifications.Entry
  @AccessibilityFocusState private var hasFocus: Bool

  var body: some View {
    HStack(spacing: 8) {
      if let progress = entry.progress {
        // not cut short: how far it is comes last
        Text(progress.text).monospacedDigit().fixedSize()
        if let fraction = progress.fraction {
          ProgressView(value: fraction).tint(.neutralControl).frame(width: 96)
        }
      } else if let message = entry.message {
        Text(message.text).lineLimit(1).truncationMode(.tail)
      }
    }
    .frame(height: ToastPanel.height)
    .contentShape(.rect)
    .onTapGesture { all.open(at: entry.id) }
    .help(([entry.progress?.text ?? entry.message?.text ?? ""] + (entry.message?.details ?? [])).joined(separator: "\n"))
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityHint("Opens the notifications.")
    .accessibilityFocused($hasFocus)
    .onChange(of: hasFocus) { all.hold(.focus, hasFocus) }
  }
}

/// what runs and what came of the rest, until the app ends
struct HistoryView: View {
  let all: Notifications
  let showInFinder: ([String]) -> Void
  @State private var height: CGFloat = 0

  var body: some View {
    let entries = all.history
    VStack(spacing: 0) {
      HStack {
        Text("Notifications").font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        if all.canClear { Button("Clear") { all.clear() } }
      }
      .frame(minHeight: 24)
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      Divider()
      if entries.isEmpty {
        Text("No Notifications").foregroundStyle(.readableSecondary).padding(32)
      } else {
        ScrollViewReader { scroll in
          ScrollView {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(entries) { entry in
                VStack(spacing: 0) {
                  if entry.id != entries.first?.id { Divider().padding(.leading, 16) }
                  row(entry)
                }
              }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
          }
          .frame(height: min(max(height, 40), 400))
          // once it has its height
          .onChange(of: height > 0) { if let target = all.target { scroll.scrollTo(target) } }
        }
      }
    }
    .frame(width: 360)
  }

  private func row(_ entry: Notifications.Entry) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        if let progress = entry.progress {
          if let fraction = progress.fraction {
            ProgressView(value: fraction) { Text(progress.text).monospacedDigit() }
              // the same for every count
              .frame(width: 200)
              .tint(.neutralControl)
          } else {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(progress.text)
          }
        } else if let message = entry.message {
          VStack(alignment: .leading, spacing: 4) {
            Text(message.text).fontWeight(message.details.isEmpty ? nil : .semibold)
            ForEach(message.details, id: \.self) { Text($0).foregroundStyle(.readableSecondary) }
          }
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
        }
        Spacer(minLength: 0)
        if let stop = entry.progress?.stop { StopButton(title: stop.title, help: stop.help) { stop() } }
        if let failures = entry.message?.failures, !failures.isEmpty {
          let isUnfolded = all.unfolded.contains(entry.id)
          Button(isUnfolded ? "Hide Details" : "Details") { withMotion { all.toggleFailures(of: entry.id) } }
        }
        ForEach(all.offers(of: entry)) { offer in
          Button(offer.title) { all.take(offer) }.help(offer.help ?? "")
        }
      }
      Text(entry.date.formatted(date: Calendar.current.isDateInToday(entry.date) ? .omitted : .abbreviated, time: .shortened))
        .font(.callout)
        .foregroundStyle(.readableSecondary)
      if all.unfolded.contains(entry.id), let failures = entry.message?.failures {
        FailuresList(failures: failures) { path in
          all.close()
          showInFinder([path])
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
  }
}

/// the names of what failed, and why
private struct FailuresList: View {
  let failures: [FileFailure]
  let showInFinder: (String) -> Void
  @State private var there: Set<String> = []
  @State private var height: CGFloat = 0

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 8) {
        // by place: a file can be there twice, for the Mac and the backup
        ForEach(Array(failures.enumerated()), id: \.offset) { _, failure in
          HStack(spacing: 8) {
            VStack(alignment: .leading) {
              if !failure.name.isEmpty { Text(failure.name).lineLimit(1).truncationMode(.middle) }
              Text(failure.reason).font(.callout).foregroundStyle(.readableSecondary)
            }
            .textSelection(.enabled)
            .help(failure.path)
            Spacer(minLength: 0)
            if there.contains(failure.path) {
              Button(FinderFiles.title) { showInFinder(failure.path) }.controlSize(.small)
            }
          }
        }
      }
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
    .frame(height: min(max(height, 32), 200))
    .padding(.top, 4)
    .task { there = await Notifications.existing(failures.map(\.path)) }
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
