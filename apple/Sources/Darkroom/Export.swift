import AppKit
import DarktableKit
import SwiftUI

/// File > Export: the sheet's settings, and an export running behind the
/// window once the sheet is gone. it takes a list of images; today that is
/// the open one
@MainActor @Observable
final class ExportModel {
  /// what this build can write, read once darktable is up
  private(set) var formats: [ExportFormat] = []
  /// the sheet is up
  var showingSheet = false
  /// what the sheet shows, saved as the last used when it exports
  var settings = ExportSettings()
  /// the built-in and the user's presets, and the one exported with last
  private(set) var presets = ExportPresets.load()
  /// the preset the sheet's settings came from, nil for none
  private(set) var presetID: String?
  /// the files the sheet's settings would write now, per image
  private(set) var names: [[String]]?
  private let exporting = Exporting()
  var phase: Exporting.Phase { exporting.phase }
  /// an export that failed, for its alert
  private(set) var failure: (title: String, message: String)?
  var showingFailure = false

  /// the export of `phase` goes to Photos
  private(set) var isToPhotos = false
  @ObservationIgnored var photos: (any PhotosGate)?

  /// the editor's: darktable, once it has started, and what is exported
  @ObservationIgnored var engine: (() async -> Engine?)?
  @ObservationIgnored var paths: () -> [String] = { [] }
  /// what the window shows of `paths` now is in the library, which an export
  /// reads: false if it could not be written
  @ObservationIgnored var save: (() async -> Bool)?
  @ObservationIgnored private var naming: Task<Void, Never>?
  @ObservationIgnored private var dismissing: Task<Void, Never>?

  var running: Bool { exporting.isRunning }
  /// one that quitting would end. it was not asked to stop
  var isInterruptible: Bool { running && !exporting.isStopping }

  /// File > Export…: the sheet, with the settings used last
  func present() {
    guard !running else { return }
    settings = ExportSettings.load()
    presets = ExportPresets.load()
    presetID = presets.lastUsedID
    // settings saved before there were presets may be one of them
    if presetID == nil { presetID = presets.all.first { $0.matches(settings) }?.id }
    names = nil
    showingSheet = true
    Task {
      await loadFormats()
      settingsChanged()
    }
  }

  private func loadFormats() async {
    guard formats.isEmpty, let engine = await engine?() else { return }
    formats = await Task.detached(priority: .userInitiated) { engine.exportFormats() }.value
  }

  // MARK: presets

  /// the preset the settings came from
  var preset: ExportPreset? { presets.preset(presetID) }

  /// the settings were changed after the preset was chosen
  var presetEdited: Bool { preset.map { !$0.matches(settings) } ?? false }

  /// the preset's name as the sheet shows it, "Web (Edited)"
  var presetTitle: String {
    guard let preset else { return "Custom" }
    return presetEdited ? "\(preset.name) (Edited)" : preset.name
  }

  /// why a preset cannot be chosen, if it cannot
  func unavailableReason(_ preset: ExportPreset) -> String? { preset.unavailableReason(formats: formats) }

  /// fill every setting from a preset; choosing the edited one again
  /// goes back to it
  func choose(_ id: String) {
    guard let preset = presets.preset(id), unavailableReason(preset) == nil else { return }
    settings = preset.settings
    presetID = id
  }

  /// Save as Preset…: the settings as a new preset, which becomes the chosen one
  @discardableResult
  func saveAsPreset(_ name: String) -> Bool {
    guard let preset = presets.add(name: name, settings: settings) else { return false }
    presetID = preset.id
    presets.save()
    return true
  }

  /// Update Preset: the chosen user preset takes the settings
  @discardableResult
  func updatePreset() -> Bool {
    guard let presetID, presets.update(presetID, settings: settings) else { return false }
    presets.save()
    return true
  }

  @discardableResult
  func renamePreset(_ name: String) -> Bool {
    guard let presetID, presets.rename(presetID, to: name) else { return false }
    presets.save()
    return true
  }

  /// the chosen user preset goes; the settings stay as they are
  @discardableResult
  func deletePreset() -> Bool {
    guard let presetID, presets.delete(presetID) else { return false }
    self.presetID = nil
    presets.save()
    return true
  }

  /// the preset File > Export with exports with, when it can
  var quickPreset: ExportPreset? {
    guard let preset = presets.lastUsed, unavailableReason(preset) == nil else { return nil }
    return preset
  }

  /// File > Export with “<preset>”: the last used preset's own settings,
  /// without the sheet
  func exportWithLastPreset() {
    guard !running, !showingSheet else { return }
    Task {
      await loadFormats()
      guard let preset = quickPreset else { return }
      presetID = preset.id
      start(preset.settings)
    }
  }

  var format: ExportFormat? { formats.first { $0.name == settings.format } }

  /// the sheet's settings changed: the file names follow, read off the
  /// main thread since they look at the library and the disk
  func settingsChanged() {
    naming?.cancel()
    let settings = settings, paths = paths()
    naming = Task {
      try? await Task.sleep(for: .milliseconds(80))
      guard !Task.isCancelled, !paths.isEmpty, let engine = await engine?() else { return }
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
    // the sheet opens next time on this preset, edited or not
    presets.lastUsedID = presetID
    presets.save()
    showingSheet = false
    dismissing?.cancel()
    isToPhotos = settings.toPhotos
    exporting.start { [self] in
      let paths = paths()
      guard await save?() == true else { throw ExportProblem.notSaved }
      guard !paths.isEmpty else { throw ExportProblem.refused }
      guard settings.toPhotos else {
        guard let job = await engine?()?.export(settings, paths: paths) else { throw ExportProblem.refused }
        return job
      }
      guard let photos, await photos.mayAdd() else { throw ExportProblem.noPhotos }
      let folder = try PhotosExport.newFolder()
      var own = settings
      (own.folder, own.conflict) = (folder.path, .uniqueName)
      guard let job = await engine?()?.export(own, paths: paths) else {
        try? FileManager.default.removeItem(at: folder)
        throw ExportProblem.refused
      }
      return PhotosExport(job, to: photos, by: folder)
    } finished: { [self] in finish($0) } failed: { [self] in fail($0.title, $0.message) }
  }

  /// stop before the next image; the one being rendered is not kept
  func cancel() { exporting.cancel() }
  func finished() async { await exporting.finished() }

  /// the result is in. failures get an alert; the rest a quiet note that
  /// goes away by itself
  private func finish(_ result: ExportResult) {
    if let failed = result.failures.first {
      let name = URL(filePath: failed.source).lastPathComponent
      fail(result.images.count == 1 ? "“\(name)” could not be exported."
                                    : "\(result.failures.count) of \(result.images.count) images could not be exported.",
           failed.error.map(Self.sentence) ?? "darktable could not write the file.")
    }
    dismissing = Task {
      try? await Task.sleep(for: .seconds(8))
      if !Task.isCancelled { exporting.dismiss() }
    }
  }

  func dismissNote() {
    dismissing?.cancel()
    exporting.dismiss()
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
  /// Save as Preset… or Rename…, with the name it starts from
  @State private var naming: PresetNaming?
  @State private var confirmingDelete = false

  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section {
          presetMenu
        }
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
                SizeField(title: "Long Edge", value: $export.settings.longEdge, range: ExportSettings.longEdges)
                  .frame(width: 72)
                Text("pixels").foregroundStyle(.secondary)
              }
            }
            Toggle("Allow Enlarging", isOn: $export.settings.allowEnlarging)
          case .percent:
            LabeledContent("Scale") {
              HStack(spacing: 4) {
                SizeField(title: "Scale", value: $export.settings.percent, range: ExportSettings.percents)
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
          Picker("Export to", selection: $export.settings.toPhotos) {
            Text("Folder").tag(false)
            Text("Photos").tag(true)
          }
          if !export.settings.toPhotos {
            FolderChoice(title: "Folder", path: export.settings.folder) { choosingFolder = true }
          }
          TextField("File Name", text: $export.settings.template)
          if !export.settings.toPhotos {
            Picker("If a File Exists", selection: $export.settings.conflict) {
              Text("Keep Both").tag(ExportSettings.Conflict.uniqueName)
              Text("Replace").tag(ExportSettings.Conflict.overwrite)
              Text("Skip").tag(ExportSettings.Conflict.skip)
            }
          }
        } footer: {
          if export.settings.toPhotos {
            Footnote(text: "Added as a new photo. The original in Photos stays as it is.")
          } else if let note = nameNote { Footnote(text: note).textSelection(.enabled) }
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
    .sheet(item: $naming) { naming in
      PresetNameSheet(naming: naming, presets: export.presets) { name in
        switch naming.kind {
        case .save: export.saveAsPreset(name)
        case .rename: export.renamePreset(name)
        }
      }
    }
    .confirmationDialog("Delete the preset “\(export.preset?.name ?? "")”?", isPresented: $confirmingDelete) {
      Button("Delete", role: .destructive) { export.deletePreset() }
    } message: {
      Text("The current settings stay as they are.")
    }
    .onChange(of: export.settings) { export.settingsChanged() }
    .onChange(of: export.settings.format) {
      // the bit depth the new format has nearest what was chosen
      if let format = export.format { export.settings.bitDepth = format.depth(for: export.settings.bitDepth) }
    }
  }

  /// the presets, the one the settings came from selected, then what can
  /// be done with them: a pop-up like the sheet's others, with its
  /// commands after the choices, as the print panel's Presets menu has
  private var presetMenu: some View {
    let user = export.preset.map { !$0.isBuiltIn } ?? false
    let selection = Binding<PresetChoice> {
      export.presetID.map(PresetChoice.preset) ?? .custom
    } set: { choice in
      switch choice {
      // choosing the edited preset again goes back to it
      case .preset(let id): export.choose(id)
      case .custom: break
      case .save:
        // unedited, it duplicates the preset: a built-in's only way to change
        let name = export.preset.map { export.presetEdited ? "" : export.presets.copyName(of: $0.name) } ?? ""
        naming = PresetNaming(kind: .save, name: name)
      case .update: export.updatePreset()
      case .rename: naming = PresetNaming(kind: .rename, name: export.preset?.name ?? "", presetID: export.presetID)
      case .delete: confirmingDelete = true
      }
    }
    return Picker("Preset", selection: selection) {
      if export.presetID == nil { Text("Custom").tag(PresetChoice.custom) }
      presetItems(ExportPresets.builtIns)
      if !export.presets.user.isEmpty {
        Divider()
        presetItems(export.presets.user)
      }
      Divider()
      Text("Save as Preset…").tag(PresetChoice.save)
      Text("Update Preset").tag(PresetChoice.update)
        .selectionDisabled(!user || !export.presetEdited)
      Text("Rename Preset…").tag(PresetChoice.rename)
        .selectionDisabled(!user)
      Text("Delete Preset…").tag(PresetChoice.delete)
        .selectionDisabled(!user)
    }
  }

  private func presetItems(_ presets: [ExportPreset]) -> some View {
    ForEach(presets) { preset in
      let reason = export.unavailableReason(preset)
      Text(preset.id == export.presetID ? export.presetTitle : preset.name)
        .tag(PresetChoice.preset(preset.id))
        .selectionDisabled(reason != nil)
        .help(reason ?? "")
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

/// a size counts as it is typed: a field of a number tells it only once it is
/// left, and a click on Export leaves none
private struct SizeField: View {
  let title: String
  @Binding var value: Int
  let range: ClosedRange<Int>
  @State private var text = ""
  @FocusState private var isFocused: Bool

  var body: some View {
    TextField(title, text: $text)
      .labelsHidden()
      .focused($isFocused)
      .onChange(of: value, initial: true) { if ExportSettings.typed(text, in: range)?.value != value { text = String(value) } }
      .onChange(of: text) {
        guard let typed = ExportSettings.typed(text, in: range) else { return }
        if value != typed.value { value = typed.value }
        if text != typed.text { text = typed.text }
      }
      .onChange(of: isFocused) { if !isFocused { text = String(value) } }
  }
}

/// an item of the preset pop-up: a preset, or a command
enum PresetChoice: Hashable {
  case preset(String), custom, save, update, rename, delete
}

/// what the preset name sheet is for
struct PresetNaming: Identifiable {
  enum Kind { case save, rename }
  let kind: Kind
  let name: String
  /// the preset being renamed
  var presetID: String?
  var id: Kind { kind }
}

/// a name for a new preset, or a preset's new name
struct PresetNameSheet: View {
  let naming: PresetNaming
  let presets: ExportPresets
  let done: (String) -> Void
  @State private var name = ""
  @Environment(\.dismiss) private var dismiss

  private var problem: ExportPresets.NameProblem? {
    // renaming to its own name is no change, not a clash
    presets.problem(naming: name, except: naming.presetID)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(naming.kind == .save ? "Save the current settings as a preset:" : "Rename the preset:")
      TextField("Preset Name", text: $name)
        .labelsHidden()
        .frame(width: 260)
      Text(problem == .taken ? "A preset of that name exists." : " ")
        .font(.callout)
        .foregroundStyle(.secondary)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button(naming.kind == .save ? "Save" : "Rename") {
          done(name)
          dismiss()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(problem != nil)
      }
    }
    .padding(20)
    .onAppear { name = naming.name }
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
        CornerNote {
          if count > 1 {
            ProgressView(value: Double(done), total: Double(count)) {
              Text("Exporting \(min(done + 1, count)) of \(count)…")
            }
            .frame(width: 180)
          } else {
            ProgressView().controlSize(.small)
            Text("Exporting…")
          }
          StopButton(title: "Stop Export", help: "Stop the export") { export.cancel() }
        }
      case .finished(let result):
        if result.failures.isEmpty {
          CornerNote {
            Text(summary(result))
            if !result.files.isEmpty {
              Button("Show in Finder") { export.reveal(result) }
            }
            CloseButton { export.dismissNote() }
          }
        }
      }
    }
    .animation(.default, value: export.phase)
  }

  private func summary(_ result: ExportResult) -> String {
    let written = result.images.filter { $0.status == .exported }.count
    let skipped = result.images.filter { $0.status == .skipped }.count
    if result.canceled && written == 0 { return "Export stopped." }
    if written == 0 && skipped > 0 { return skipped == 1 ? "Skipped: the file exists." : "Skipped \(skipped) images: their files exist." }
    if export.isToPhotos { return written == 1 ? "Added to Photos." : "\(written) images added to Photos." }
    let folder = result.files.first.map { URL(filePath: $0).deletingLastPathComponent().lastPathComponent } ?? ""
    return written == 1 ? "Exported to \(folder)." : "Exported \(written) images to \(folder)."
  }
}

/// a quiet note over the canvas's corner: what runs behind the window, and what
/// it did
struct CornerNote<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    HStack(spacing: 10) { content }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .overlayPanel()
      .transition(.opacity)
  }
}
