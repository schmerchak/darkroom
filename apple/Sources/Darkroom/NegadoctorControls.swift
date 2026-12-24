import DarktableKit
import SwiftUI

/// negadoctor, laid out by hand: introspection lists neither its film base
/// nor its color corrections, which are per-channel arrays. the order is
/// darktable's (negadoctor.c gui_init): the film, its base and density
/// range, the scan's exposure bias, then the virtual paper. darktable's
/// pickers, which measure an area of the image, are two buttons: each
/// waits for an area to be drawn on the canvas, or for Whole Image
/// (PickPrompt), then measures it (Negadoctor)
struct NegadoctorControls: View {
  let model: EditorModel
  let module: ModuleState
  /// View > Show Hidden Settings is on
  let showHidden: Bool
  @State private var corrections = false

  private func field(_ name: String) -> FieldState? { module.field(named: name) }

  var body: some View {
    let stock = (field("film_stock")?.value ?? 1).integer().flatMap(Negadoctor.Stock.init(rawValue:)) ?? .color
    if let film = field("film_stock") {
      Picker("Film", selection: Binding(
        get: { film.value.integer() ?? .min },
        set: { model.set(module, film, value: Double($0)) })) {
        Text("Black and white").tag(Negadoctor.Stock.blackAndWhite.rawValue)
        Text("Color").tag(Negadoctor.Stock.color.rawValue)
      }
      .help("Black-and-white film has one film base; color film has one per channel.")
      .readableLabel()
    }

    filmBase(stock)

    VStack(alignment: .leading, spacing: 6) {
      HStack {
        pickButton("Sample Film Base", .filmBase,
                   help: "Measure the film base: drag over clear film on the image, such as the rebate between frames, or measure the whole image.")
        pickButton("Auto Adjust", .autoAdjust,
                   help: stock == .blackAndWhite
                     ? "Measure the film base, then set the density range, scan exposure bias, paper black and print exposure from the area you drag over on the image, or the whole image, and take out the scan's color cast."
                     : "Measure the film base, then set the density range, scan exposure bias, paper black and print exposure from the area you drag over on the image, or the whole image.")
        if model.measuringNegative {
          ProgressView().controlSize(.small)
        }
      }
      .disabled(model.measuringNegative)
      // the buttons' result, in their row
      if model.negativeBase == .shadows {
        // not a Label: in the inspector's list it kept to one line
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          Image(systemName: "exclamationmark.triangle")
          Text("No film rebate was found, so the film base is an estimate from the thinnest shadows. For an exact base, use Sample Film Base and drag over clear film.")
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(.readableSecondary)
      }
    }

    control("D_max", "Density range",
            help: "The film's density from the base to the densest part, which prints white.")
    control("offset", "Scan exposure bias",
            help: "Shifts the scan's exposure before the inversion, so blacks are neither clipped nor pale.")
    control("black", "Paper black",
            help: "The density of black on the print: global contrast without clipping the shadows.")
    control("gamma", "Paper grade",
            help: "The paper's contrast grade. A dense negative wants a high grade.")
    control("soft_clip", "Paper gloss",
            help: "Highlights past this level are compressed gradually instead of clipping, as on matte paper.")
    PrintExposure(model: model, module: module)

    SettingsDisclosure(title: "Color correction", isExpanded: $corrections) {
      channels("wb_low", ["Shadows red", "Shadows green", "Shadows blue"],
               help: "Offsets the shadows' color so blacks are neutral. Auto Adjust sets these for black-and-white film.")
      channels("wb_high", ["Highlights red", "Highlights green", "Highlights blue"],
               help: "Gains on the highlights' color so whites are neutral, or toned.")
    }
  }

  /// one base for black-and-white film, one per channel for color. the
  /// other channels are hidden for black-and-white film, as darktable does
  @ViewBuilder
  private func filmBase(_ stock: Negadoctor.Stock) -> some View {
    let shown = Negadoctor.filmBaseChannels(stock)
    let names = stock == .blackAndWhite ? ["Film base"] : ["Film base red", "Film base green", "Film base blue"]
    ForEach(0..<3, id: \.self) { c in
      if let base = field("Dmin[\(c)]") {
        if shown.contains(c) {
          number(base, names[c]) { model.set(module, base, value: $0) }
            .help("The film base's transmission: the clear film's brightness in the scan.")
        } else if showHidden {
          // grayed out, saying why, as ModuleSection shows a hidden setting
          VStack(alignment: .leading, spacing: 2) {
            number(base, ["Film base red", "Film base green", "Film base blue"][c]) { _ in }
              .disabled(true)
            Text("Black-and-white film reads one film base.")
              .font(.caption)
              .foregroundStyle(.readableSecondary)
          }
        }
      }
    }
  }

  /// on while the canvas waits for an area for this measure: clicking it
  /// again, or Esc, stops waiting
  private func pickButton(_ title: String, _ pick: NegativePick, help: String) -> some View {
    Toggle(title, isOn: Binding(
      get: { model.picking == pick },
      set: { $0 ? model.arm(pick, module) : model.cancelPick() }))
      .toggleStyle(.button)
      .help(help)
  }

  /// a setting in darktable's units. none depends on another's value
  private func number(_ field: FieldState, _ label: String, set: @escaping (Double) -> Void) -> FieldControl {
    let op = module.info.op
    return FieldControl(field: field, choices: [], label: label,
                        display: ParamRules.display(of: field.info, op: op, values: [:]),
                        range: ParamRules.sliderRange(of: field.info, op: op, values: [:]), set: set)
  }

  @ViewBuilder
  private func control(_ name: String, _ label: String, help: String) -> some View {
    if let f = field(name) {
      number(f, label) { model.set(module, f, value: $0) }
        .help(help)
    }
  }

  @ViewBuilder
  private func channels(_ name: String, _ labels: [String], help: String) -> some View {
    ForEach(0..<3, id: \.self) { c in
      if let f = field("\(name)[\(c)]") {
        number(f, labels[c]) { model.set(module, f, value: $0) }
          .help(help)
      }
    }
  }
}

/// the print exposure in EV, as darktable shows it; the param is a linear
/// factor, 0.5 to 2 (negadoctor.c:89-90, gui_changed() and gui_update())
private struct PrintExposure: View {
  let model: EditorModel
  let module: ModuleState
  @State private var hold = SliderHold()

  var body: some View {
    if let field = module.field(named: "exposure") {
      let ev = log2(max(field.value, 0.5))
      let set = { (ev: Double) in model.set(module, field, value: pow(2, min(max(ev, -1), 1))) }
      VStack(alignment: .leading, spacing: 2) {
        LabeledContent("Print exposure") {
          HStack(spacing: 2) {
            ValueField(label: "Print exposure", value: ev, format: ValueFormat(fractionLength: 2, unit: " EV"), commit: set)
              .frame(width: 64)
            Text(" EV").foregroundStyle(.readableSecondary).accessibilityHidden(true)
          }
        }
        .readableLabel()
        HeldSlider(label: "Print exposure", value: Binding(get: { ev }, set: set), range: -1...1, span: -1...1, hold: hold)
          .labelsHidden()
          .tint(.neutralControl)
      }
      .help("The print's exposure, in EV.")
      .contextMenu {
        if field.value != field.info.defaultValue {
          Button("Reset to Default") { model.set(module, field, value: field.info.defaultValue) }
        }
      }
    }
  }
}
