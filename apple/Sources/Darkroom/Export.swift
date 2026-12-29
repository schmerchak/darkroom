import AppKit
import DarktableKit
import SwiftUI

/// File > Export: the sheet's settings, and an export running behind the
/// window once the sheet is gone. it takes the selected photos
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
  @ObservationIgnored var gate: (any PhotosGate)?

  /// the editor's: darktable, once it has started, and what is exported
  @ObservationIgnored var engine: (() async -> Engine?)?
  /// the selected photos as they are listed, and the one that goes first
  @ObservationIgnored var selected: () -> (photos: [Int], first: Int?) = { ([], nil) }
  /// photos the library does not have yet are added to it: their ids there
  @ObservationIgnored var admit: (([Int]) async -> [Int])?
  /// what the window shows of these now, and what is being done with them, is
  /// in the library, which an export reads: false if it could not be written
  @ObservationIgnored var save: (([Int]) async -> Bool)?
  /// what the sheet is for: selected as it came up
  private(set) var chosen: [Int] = []
  /// what is being exported, in the job's order
  @ObservationIgnored private var exported: [Int] = []
  @ObservationIgnored private var naming: Task<Void, Never>?
  @ObservationIgnored private var dismissing: Task<Void, Never>?

  var running: Bool { exporting.isRunning }
  /// one that quitting would end. it was not asked to stop
  var isInterruptible: Bool { running && !exporting.isStopping }

  static func title(_ photos: Int) -> String { photos > 1 ? "Export \(photos.formatted()) Photos…" : Shortcut.export.name }

  /// File > Export…: the sheet, with the settings used last. for the selected
  /// photos if not for these
  func present(_ photos: [Int]? = nil) {
    guard !running else { return }
    chosen = photos ?? selected().photos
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
    // those selected now, not once the formats are read
    let photos = selected().photos
    Task {
      await loadFormats()
      guard let preset = quickPreset, !running, !showingSheet else { return }
      presetID = preset.id
      start(preset.settings, photos)
    }
  }

  var format: ExportFormat? { formats.first { $0.name == settings.format } }

  /// the sheet's settings changed: the file names follow, read off the
  /// main thread since they look at the library and the disk
  func settingsChanged() {
    naming?.cancel()
    // the others are added once it is their export. a name shows the template
    // as well for two hundred as for all, and typing is not to wait
    let settings = settings, paths = chosen.filter(LibraryPhoto.isInLibrary).prefix(200).map(String.init)
    naming = Task {
      try? await Task.sleep(for: .milliseconds(80))
      guard !Task.isCancelled, !paths.isEmpty, let engine = await engine?() else { return }
      let names = await Task.detached(priority: .userInitiated) {
        engine.exportNames(settings, paths: paths)
      }.value
      if !Task.isCancelled { self.names = names }
    }
  }

  /// export with these settings: the sheet's Export button. the sheet goes away at once and
  /// the export goes on behind the window
  func start(_ settings: ExportSettings, _ photos: [Int]? = nil) {
    let photos = photos ?? chosen
    guard !running, !photos.isEmpty else { return }
    settings.save()
    self.settings = settings
    // the sheet opens next time on this preset, edited or not
    presets.lastUsedID = presetID
    presets.save()
    showingSheet = false
    dismissing?.cancel()
    isToPhotos = settings.toPhotos
    exported = []
    let first = selected().first
    exporting.start(count: photos.count) { [self] in
      let ids = await admit?(photos) ?? []
      guard !ids.isEmpty else { throw ExportProblem.notAdded }
      guard await save?(ids) == true else { throw ExportProblem.notSaved }
      guard let engine = await engine?() else { throw ExportProblem.refused }
      @MainActor func job(_ settings: ExportSettings) async throws -> ExportJob {
        let at = ids.firstIndex { $0 == first } ?? 0
        let job = await Task.detached(priority: .userInitiated) { engine.export(settings, paths: ids.map(String.init), first: at) }.value
        guard let job else { throw ExportProblem.refused }
        exported = ids
        return job
      }
      guard settings.toPhotos else { return try await job(settings) }
      guard let gate, await gate.mayAdd() else { throw ExportProblem.noPhotos }
      let folder = try PhotosExport.newFolder()
      var own = settings
      (own.folder, own.conflict) = (folder.path, .uniqueName)
      do { return PhotosExport(try await job(own), to: gate, by: folder) } catch {
        try? FileManager.default.removeItem(at: folder)
        throw error
      }
    } finished: { [self] in finish($0) } failed: { [self] in fail($0.title, $0.message) }
  }

  /// stop before the next image; the one being rendered is not kept
  func cancel() { exporting.cancel() }
  func finished() async { await exporting.finished() }
  /// once none of these is being exported. those that wait their turn do not
  /// keep anyone
  func letsGo(of photos: [Int]) async {
    while let at = exporting.at, exported.indices.contains(at), photos.contains(exported[at]) {
      try? await Task.sleep(for: .milliseconds(20))
    }
  }

  /// the result is in. the only photo gets an alert if it failed; the rest a
  /// quiet note, which goes away by itself unless it has problems to tell
  private func finish(_ result: ExportResult) {
    if result.images.count == 1, let failed = result.problems.first {
      return fail("“\(failed.name)” could not be exported.", failed.reason)
    }
    guard result.problems.isEmpty else { return }
    dismissing = Task {
      try? await Task.sleep(for: .seconds(8))
      if !Task.isCancelled { exporting.dismiss() }
    }
  }

  func dismissNote() {
    dismissing?.cancel()
    exporting.dismiss()
  }

  private func fail(_ title: String, _ message: String) {
    failure = (title, message)
    showingFailure = true
  }

  /// Show in Finder: the files written, selected. a template may spread them
  /// over many folders, each a window of its own: the first one's then
  func reveal(_ result: ExportResult) {
    let files = result.files.map { URL(filePath: $0) }, folder = files.first?.deletingLastPathComponent()
    NSWorkspace.shared.activateFileViewerSelecting(files.filter { $0.deletingLastPathComponent() == folder })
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
            Footnote(text: imageCount == 1 ? "Added as a new photo. The original in Photos stays as it is."
                                            : "Added as new photos. The originals in Photos stay as they are.")
          } else if let note = nameNote { Footnote(text: note).textSelection(.enabled) }
        }
      }
      .formStyle(.grouped)
      .scrollDisabled(true)

      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { export.showingSheet = false }
          .keyboardShortcut(.cancelAction)
        Button(imageCount == 1 ? "Export" : "Export \(imageCount.formatted()) Photos") { export.start(export.settings) }
          .keyboardShortcut(.defaultAction)
          .disabled(export.format == nil || export.settings.template.trimmingCharacters(in: .whitespaces).isEmpty)
      }
      .padding([.horizontal, .bottom], 20)
      .padding(.top, 4)
    }
    .frame(width: 440)
    .fixedSize(horizontal: false, vertical: true)
    .navigationTitle(imageCount == 1 ? "Export Photo" : "Export \(imageCount.formatted()) Photos")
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
    guard let names = export.names, !names.isEmpty else { return nil }
    // Replace leaves one out where the file is another photo
    let replaces = export.settings.conflict == .overwrite, left = names.count(where: \.isEmpty)
    if imageCount == 1, let files = names.first {
      if files.isEmpty { return replaces ? "The file of that name is a photo itself, and won’t be replaced." : "A file of that name exists, so the photo will be skipped." }
      return files.map { URL(filePath: $0).lastPathComponent }.joined(separator: ", ")
    }
    var lines: [String] = []
    if let example = names.first(where: { !$0.isEmpty })?.first {
      lines.append("\(URL(filePath: example).lastPathComponent) and \((imageCount - 1).formatted()) more")
    }
    // it is known only if all were asked for
    if left > 0, names.count == imageCount {
      lines.append("\(left.formatted()) of \(imageCount.formatted()) photos won’t be exported: \(replaces ? "the files to replace are photos themselves" : "their files exist").")
    }
    return lines.isEmpty ? nil : lines.joined(separator: "\n")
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
            NoteProgress("Exporting \(min(done + 1, count).formatted()) of \(count.formatted())…", done: done, total: count)
          } else {
            ProgressView().controlSize(.small)
            Text("Exporting…")
          }
          StopButton(title: "Stop Export", help: "Stop. Photos already exported stay.") { export.cancel() }
        }
      // the only one has its alert
      case .finished(let result) where result.images.count > 1 || result.problems.isEmpty:
        CornerNote {
          NoteText(result.summary(toPhotos: export.isToPhotos))
          if result.problems.count > 1 { FailuresButton(failures: result.problems) }
          if !result.files.isEmpty {
            Button("Show in Finder") { export.reveal(result) }
          }
          CloseButton { export.dismissNote() }
        }
      case .finished: EmptyView()
      }
    }
    .motion(value: export.phase)
  }
}

/// in a CornerNote, how far it is
struct NoteProgress: View {
  let text: String, done: Int, total: Int
  init(_ text: String, done: Int, total: Int) { (self.text, self.done, self.total) = (text, done, total) }

  var body: some View {
    ProgressView(value: Double(done), total: Double(total)) { Text(text).monospacedDigit() }.frame(width: 240)
  }
}

/// in a CornerNote, a sentence or a few
struct NoteText: View {
  let text: String
  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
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
