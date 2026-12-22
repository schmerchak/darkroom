import DarktableKit
import SwiftUI

/// spektrafilm's film, paper and format, chosen from its data pack, and
/// the pack's status while there is nothing to choose from. darktable's
/// module has the same menus (spektrafilm.c gui_update); what a choice
/// sets is in SpektrafilmPack
struct SpektrafilmControls: View {
  let model: EditorModel
  let module: ModuleState
  /// View > Show Hidden Settings is on
  let showHidden: Bool

  var body: some View {
    if let pack = model.film {
      if pack.state != .ok { FilmDataStatus(model: model, pack: pack) }
      if pack.usable { StockPickers(model: model, module: module, pack: pack, showHidden: showHidden) }
    } else {
      // reading the pack takes tens of ms, on a worker
      ProgressView("Reading film data…")
        .controlSize(.small)
    }
  }
}

private struct StockPickers: View {
  let model: EditorModel
  let module: ModuleState
  let pack: SpektrafilmPack
  let showHidden: Bool
  /// Custom chosen in the format menu while the size is still a preset's
  @State private var customFormat = false

  private var values: [String: Double] {
    Dictionary(uniqueKeysWithValues: module.fields.map { ($0.info.name, $0.value) })
  }

  var body: some View {
    let values = values
    let film = pack.film(values)
    Picker("Film", selection: Binding(
      get: { film?.hash },
      set: { hash in
        guard let new = pack.stocks.first(where: { !$0.printing && $0.hash == hash }) else { return }
        model.set(module, pack.choose(film: new, values))
      })) {
      ForEach(pack.filmGroups) { group in
        Section(group.title) {
          ForEach(group.stocks) { Text($0.name).tag(Optional($0.hash)) }
        }
      }
    }
    .readableLabel()
    development("development_min", label: "Film development", stock: film, values: values,
                hidden: "This film is characterized at one development time.")

    // a slide has no print stage (_update_print_sensitivity()), so the
    // menu would offer a paper it never sees
    if film?.positive != true {
      paperPicker(film: film, values: values)
    } else if showHidden {
      paperPicker(film: film, values: values)
        .disabled(true)
        .hiddenReason("Slide film isn't printed.")
    }
    development("print_development_min", label: "Paper development", stock: pack.paper(values), values: values,
                hidden: pack.paperChoice(values) == .scan ? "Doesn't apply while the film is scanned."
                  : "This paper is characterized at one development time.")

    formatPicker(values: values)
  }

  private func paperPicker(film: SpektrafilmPack.Stock?, values: [String: Double]) -> some View {
    Picker("Paper", selection: Binding(
      get: { pack.paperChoice(values) },
      set: { model.set(module, pack.choose(paper: $0, values)) })) {
      // the automatic choice names the paper it prints on
      Text(pack.autoPaper(for: film).map { "Automatic (\($0.name))" } ?? "Automatic")
        .tag(SpektrafilmPack.PaperChoice.automatic)
      Text("None (scan the film)").tag(SpektrafilmPack.PaperChoice.scan)
      ForEach(pack.paperGroups) { group in
        Section(group.title) {
          ForEach(group.stocks) { Text($0.name).tag(SpektrafilmPack.PaperChoice.stock($0.hash)) }
        }
      }
    }
    .help("The paper the film is printed on. Automatic follows the film's own print stock.")
    .readableLabel()
  }

  /// a stock's development time: a menu of the times it is characterized
  /// at, which the value snaps to (spektrafilm.c _development_widget_update()).
  /// labeled for its stock: the film's and the paper's are both shown
  @ViewBuilder
  private func development(_ name: String, label: String, stock: SpektrafilmPack.Stock?,
                           values: [String: Double], hidden reason: String) -> some View {
    if let stock, stock.offersDevelopment {
      Picker(label, selection: Binding(
        get: { stock.development(at: values[name] ?? 0) },
        set: { model.set(module, [name: $0]) })) {
        ForEach(stock.developmentTimes, id: \.self) { Text(minutes($0)).tag($0) }
      }
      .help("Development time. \(stock.name) is characterized at these times.")
      .readableLabel()
    } else if showHidden {
      Picker(label, selection: .constant(0.0)) { Text("Standard").tag(0.0) }
        .readableLabel()
        .disabled(true)
        .hiddenReason(reason)
    }
  }

  private func minutes(_ value: Double) -> String {
    "\(value.formatted(.number.precision(.fractionLength(0...1)))) min"
  }

  /// the frame size as a film format, a size of one's own under Custom
  /// (spektrafilm.c _format_changed())
  @ViewBuilder
  private func formatPicker(values: [String: Double]) -> some View {
    let size = values["film_format_mm"] ?? 36
    let preset = customFormat ? nil : FilmFormat.preset(for: size)
    Picker("Format", selection: Binding(
      get: { preset?.millimeters ?? -1 },
      set: { mm in
        customFormat = mm < 0
        if mm > 0 { model.set(module, ["film_format_mm": mm]) }
      })) {
      Section("Still") { ForEach(FilmFormat.still) { Text($0.label).tag($0.millimeters) } }
      Section("Cine") { ForEach(FilmFormat.cine) { Text($0.label).tag($0.millimeters) } }
      Divider()
      Text("Custom").tag(-1.0)
    }
    .help("The film's size. Grain, halation and diffusion are sized on the film.")
    .readableLabel()
    if preset == nil, let field = module.fields.first(where: { $0.info.name == "film_format_mm" }) {
      FieldControl(field: field, options: [],
                   range: ParamRules.sliderRange(of: field.info, op: module.info.op, values: values)) {
        model.set(module, field, value: $0)
      }
    }
  }
}

private extension View {
  /// grayed out under View > Show Hidden Settings, saying why
  func hiddenReason(_ reason: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      self.disabled(true)
      Text(reason)
        .font(.caption)
        .foregroundStyle(.readableSecondary)
    }
  }
}

/// why there is nothing to choose: no pack, the wrong one, or one that
/// cannot be read, with the download that fixes it
private struct FilmDataStatus: View {
  let model: EditorModel
  let pack: SpektrafilmPack

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(title, systemImage: pack.state == .substitute ? "info.circle" : "exclamationmark.triangle")
        .font(.headline)
      Text(message)
        .font(.caption)
        .foregroundStyle(.readableSecondary)
        .fixedSize(horizontal: false, vertical: true)
      switch model.filmDownload {
      case .running(let message, let progress):
        ProgressView(value: progress > 0 ? progress : nil) {
          Text(DisplayText.sentence(message))
            .font(.caption)
        }
      case .failed(let reason):
        Text("The download failed: \(reason).")
          .font(.caption)
          .foregroundStyle(.readableSecondary)
        Button("Try Again") { model.downloadFilmPack() }
      default:
        Button(pack.state == .substitute ? "Download Its Film Data" : "Download Film Data") {
          model.downloadFilmPack()
        }
      }
    }
    .padding(.vertical, 4)
  }

  private var title: String {
    switch pack.state {
    case .substitute: "Different film data"
    case .unreadable: "Film data can't be read"
    default: "No film data"
    }
  }

  private var message: String {
    switch pack.state {
    case .substitute:
      "This edit was made with other film data. It's shown with the installed data, which can look different."
    case .unreadable:
      "None of the film profiles in \(pack.directory) can be read."
    default:
      "Film simulation needs data on each film and paper, a download of about 9 MB from darktable's repository on GitHub."
    }
  }
}
