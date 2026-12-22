import AppKit
import DarktableKit
import SwiftUI

/// File > Export: the sheet's settings, and an export running behind the
/// window once the sheet is gone. it takes a list of images; today that is
/// the open one
@MainActor @Observable
final class ExportModel {
  enum Phase: Equatable {
    case idle
    case running(done: Int, count: Int)
    /// what it did, and the folder it went to
    case finished(ExportResult)
  }

  /// what this build can write, read once darktable is up
  private(set) var formats: [ExportFormat] = []
  /// the sheet is up
  var showingSheet = false
  /// what the sheet shows, saved as the last used when it exports
  var settings = ExportSettings()
  /// the files the sheet's settings would write now, per image
  private(set) var names: [[String]]?
  private(set) var phase = Phase.idle
  /// an export that failed, for its alert
  private(set) var failure: (title: String, message: String)?
  var showingFailure = false

  /// the engine and the images to export, the open image's edit saved
  /// first when asked: the editor's
  @ObservationIgnored var source: ((_ save: Bool) async -> (engine: Engine, paths: [String])?)?
  @ObservationIgnored private var job: ExportJob?
  @ObservationIgnored private var naming: Task<Void, Never>?
  @ObservationIgnored private var dismissing: Task<Void, Never>?

  var running: Bool { if case .running = phase { true } else { false } }

  /// File > Export…: the sheet, with the settings used last
  func present() {
    guard !running else { return }
    settings = ExportSettings.load()
    names = nil
    showingSheet = true
    Task {
      guard let (engine, _) = await source?(false) else { return }
      if formats.isEmpty { formats = await Task.detached(priority: .userInitiated) { engine.exportFormats() }.value }
      settingsChanged()
    }
  }

  var format: ExportFormat? { formats.first { $0.name == settings.format } }

  /// the sheet's settings changed: the file names follow, read off the
  /// main thread since they look at the library and the disk
  func settingsChanged() {
    naming?.cancel()
    let settings = settings
    naming = Task {
      try? await Task.sleep(for: .milliseconds(80))
      guard !Task.isCancelled, let (engine, paths) = await source?(false) else { return }
      let names = await Task.detached(priority: .userInitiated) {
        engine.exportNames(settings, paths: paths)
      }.value
      if !Task.isCancelled { self.names = names }
    }
  }

  /// export with these settings: the sheet's Export button, and the
  /// automation channel's export command. the sheet goes away at once and
  /// the export goes on behind the window
  func start(_ settings: ExportSettings) {
    guard !running else { return }
    settings.save()
    self.settings = settings
    showingSheet = false
    dismissing?.cancel()
    phase = .running(done: 0, count: 1)
    Task {
      guard let (engine, paths) = await source?(true), !paths.isEmpty,
            let job = engine.export(settings, paths: paths)
      else {
        phase = .idle
        return fail("The export could not start.", "Check the settings and try again.")
      }
      self.job = job
      phase = .running(done: 0, count: job.count)
      let watch = Task {
        while !Task.isCancelled, case .running = phase {
          phase = .running(done: job.done, count: job.count)
          try? await Task.sleep(for: .milliseconds(100))
        }
      }
      // a pipe of its own, on a worker: the window's renders go on
      let result = await Task.detached(priority: .utility) { job.run() }.value
      watch.cancel()
      self.job = nil
      finish(result)
    }
  }

  /// stop before the next image; the one being rendered is not kept
  func cancel() { job?.cancel() }

  /// the result is in. failures get an alert; the rest a quiet note that
  /// goes away by itself
  private func finish(_ result: ExportResult) {
    phase = .finished(result)
    if let failed = result.failures.first {
      let name = URL(filePath: failed.source).lastPathComponent
      fail(result.images.count == 1 ? "“\(name)” could not be exported."
                                    : "\(result.failures.count) of \(result.images.count) images could not be exported.",
           failed.error.map(Self.sentence) ?? "darktable could not write the file.")
    }
    dismissing = Task {
      try? await Task.sleep(for: .seconds(8))
      if !Task.isCancelled { phase = .idle }
    }
  }

  func dismissNote() {
    dismissing?.cancel()
    if !running { phase = .idle }
  }

  /// the engine's reason as a sentence: darktable's own messages start
  /// lowercase and quote `so'
  static func sentence(_ reason: String) -> String {
    var s = reason.replacingOccurrences(of: #"`([^']*)'"#, with: "“$1”", options: .regularExpression)
    if let first = s.first { s.replaceSubrange(s.startIndex...s.startIndex, with: first.uppercased()) }
    return s.hasSuffix(".") ? s : s + "."
  }

  private func fail(_ title: String, _ message: String) {
    failure = (title, message)
    showingFailure = true
  }

  /// Show in Finder: the files written, selected
  func reveal(_ result: ExportResult) {
    NSWorkspace.shared.activateFileViewerSelecting(result.files.map { URL(filePath: $0) })
  }
}

/// the export's settings, showing only those that apply to the format
struct ExportSheet: View {
  @Bindable var export: ExportModel
  let profiles: [ColorProfile]
  let imageCount: Int
  @State private var choosingFolder = false

  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section {
          Picker("Format", selection: $export.settings.format) {
            ForEach(export.formats) { Text($0.label).tag($0.name) }
            // a format this build lacks, from settings saved by another
            if export.format == nil { Text(export.settings.format).tag(export.settings.format) }
          }
          if let format = export.format {
            if let q = format.quality {
              LabeledContent("Quality") {
                HStack {
                  // without a step: a step draws a tick for each value
                  Slider(value: quality(q), in: Double(q.min)...Double(q.max))
                    .labelsHidden()
                  Text("\(min(q.max, max(q.min, export.settings.quality)))")
                    .monospacedDigit()
                    .frame(minWidth: 28, alignment: .trailing)
                }
              }
            }
            if format.depths.count > 1 {
              Picker("Bit Depth", selection: depth(format)) {
                ForEach(format.depths, id: \.bits) { Text(depthLabel($0)).tag($0.bits) }
              }
            }
          }
          Picker("Color Profile", selection: profile) {
            Text("Same as Image").tag(ExportSettings.imageProfile)
            ForEach(offeredProfiles, id: \.type) { Text($0.name).tag($0.type) }
          }
        }
        Section {
          Picker("Size", selection: $export.settings.sizeMode) {
            Text("Original").tag(ExportSettings.SizeMode.original)
            Text("Long Edge").tag(ExportSettings.SizeMode.longEdge)
            Text("Percentage").tag(ExportSettings.SizeMode.percent)
          }
          switch export.settings.sizeMode {
          case .original: EmptyView()
          case .longEdge:
            LabeledContent("Long Edge") {
              HStack(spacing: 4) {
                TextField("Long Edge", value: $export.settings.longEdge, format: .number.grouping(.never))
                  .labelsHidden()
                  .frame(width: 72)
                Text("pixels").foregroundStyle(.secondary)
              }
            }
            Toggle("Allow Enlarging", isOn: $export.settings.allowEnlarging)
          case .percent:
            LabeledContent("Scale") {
              HStack(spacing: 4) {
                TextField("Scale", value: $export.settings.percent, format: .number)
                  .labelsHidden()
                  .frame(width: 52)
                Text("%").foregroundStyle(.secondary)
              }
            }
          }
        }
        Section {
          Toggle("Include Metadata", isOn: $export.settings.includeMetadata)
          Toggle("Include Location", isOn: $export.settings.includeLocation)
        }
        Section {
          LabeledContent("Folder") {
            HStack {
              Text(FileManager.default.displayName(atPath: export.settings.folder))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(export.settings.folder)
              Button("Choose…") { choosingFolder = true }
            }
          }
          TextField("File Name", text: $export.settings.template)
          Picker("If a File Exists", selection: $export.settings.conflict) {
            Text("Keep Both").tag(ExportSettings.Conflict.uniqueName)
            Text("Replace").tag(ExportSettings.Conflict.overwrite)
            Text("Skip").tag(ExportSettings.Conflict.skip)
          }
        } footer: {
          if let note = nameNote {
            Text(note)
              .font(.callout)
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .textSelection(.enabled)
          }
        }
      }
      .formStyle(.grouped)
      .scrollDisabled(true)

      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { export.showingSheet = false }
          .keyboardShortcut(.cancelAction)
        Button("Export") { export.start(export.settings) }
          .keyboardShortcut(.defaultAction)
          .disabled(export.format == nil || export.settings.template.trimmingCharacters(in: .whitespaces).isEmpty)
      }
      .padding([.horizontal, .bottom], 20)
      .padding(.top, 4)
    }
    .frame(width: 440)
    .fixedSize(horizontal: false, vertical: true)
    .navigationTitle(imageCount == 1 ? "Export Image" : "Export \(imageCount) Images")
    .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
      if case .success(let url) = result { export.settings.folder = url.path }
    }
    .fileDialogDefaultDirectory(URL(filePath: export.settings.folder))
    .fileDialogConfirmationLabel("Choose")
    .onChange(of: export.settings) { export.settingsChanged() }
    .onChange(of: export.settings.format) {
      // the bit depth the new format has nearest what was chosen
      if let format = export.format { export.settings.bitDepth = format.depth(for: export.settings.bitDepth) }
    }
  }

  /// the file one image goes to, or what happens to a batch
  private var nameNote: String? {
    guard let names = export.names else { return nil }
    if imageCount == 1, let files = names.first {
      if files.isEmpty { return "A file of that name exists, so the image will be skipped." }
      return files.map { URL(filePath: $0).lastPathComponent }.joined(separator: ", ")
    }
    let skipped = names.filter(\.isEmpty).count
    return skipped > 0 ? "\(skipped) of \(imageCount) images will be skipped: their files exist." : nil
  }

  private func quality(_ q: ExportFormat.Quality) -> Binding<Double> {
    Binding { Double(min(q.max, max(q.min, export.settings.quality))) }
      set: { export.settings.quality = Int($0.rounded()) }
  }

  private func depth(_ format: ExportFormat) -> Binding<Int> {
    Binding { format.depth(for: export.settings.bitDepth) } set: { export.settings.bitDepth = $0 }
  }

  private func depthLabel(_ d: ExportFormat.Depth) -> String {
    d.float ? "\(d.bits)-bit float" : "\(d.bits)-bit"
  }

  /// sRGB, Display P3, Adobe RGB and ProPhoto, as darktable names them,
  /// and a profile the settings hold that is not among them. darktable's
  /// other output profiles (linear, XYZ, Lab, HDR) are for special uses
  private var offeredProfiles: [ColorProfile] {
    // dt_colorspaces_color_profile_type_t
    let common = [ColorProfile.srgb, 26, 2, 21]
    var offered = common.compactMap { type in profiles.first { $0.type == type } }
    if export.settings.profileType != ExportSettings.imageProfile,
       !offered.contains(where: { $0.type == export.settings.profileType }),
       let held = ColorProfile.selected(in: profiles, type: export.settings.profileType,
                                        filename: export.settings.profileFilename) {
      offered.append(held)
    }
    return offered
  }

  private var profile: Binding<Int> {
    Binding { export.settings.profileType } set: { type in
      export.settings.profileType = type
      export.settings.profileFilename = offeredProfiles.first { $0.type == type }?.filename ?? ""
    }
  }
}

/// a running export, and then what it did, over the canvas's corner: it
/// takes no input but its own buttons, and the edit goes on meanwhile
struct ExportProgress: View {
  let export: ExportModel

  var body: some View {
    Group {
      switch export.phase {
      case .idle: EmptyView()
      case .running(let done, let count):
        note {
          if count > 1 {
            ProgressView(value: Double(done), total: Double(count)) {
              Text("Exporting \(min(done + 1, count)) of \(count)…")
            }
            .frame(width: 180)
          } else {
            ProgressView().controlSize(.small)
            Text("Exporting…")
          }
          Button("Stop Export", systemImage: "xmark.circle.fill") { export.cancel() }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Stop the export")
        }
      case .finished(let result):
        if result.failures.isEmpty {
          note {
            Text(summary(result))
            if !result.files.isEmpty {
              Button("Show in Finder") { export.reveal(result) }
            }
            Button("Close", systemImage: "xmark") { export.dismissNote() }
              .labelStyle(.iconOnly)
              .buttonStyle(.borderless)
              .help("Close")
          }
        }
      }
    }
    .animation(.default, value: export.phase)
  }

  private func note(@ViewBuilder _ content: () -> some View) -> some View {
    HStack(spacing: 10) { content() }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .background(OverlayBackground(), in: .rect(cornerRadius: 12))
      .environment(\.colorScheme, .dark)
      .padding(16)
      .transition(.opacity)
  }

  private func summary(_ result: ExportResult) -> String {
    let written = result.images.filter { $0.status == .exported }.count
    let skipped = result.images.filter { $0.status == .skipped }.count
    if result.canceled && written == 0 { return "Export stopped." }
    if written == 0 && skipped > 0 { return skipped == 1 ? "Skipped: the file exists." : "Skipped \(skipped) images: their files exist." }
    let folder = result.files.first.map { URL(filePath: $0).deletingLastPathComponent().lastPathComponent } ?? ""
    return written == 1 ? "Exported to \(folder)." : "Exported \(written) images to \(folder)."
  }
}
