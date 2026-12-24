import DarktableKit
import SwiftUI

/// white balance, as photographers set it: a menu of what to balance for,
/// then temperature and tint. its params are per-channel multipliers and a
/// mode (temperature.c); the multipliers stay reachable under a disclosure.
/// while color calibration adapts to an illuminant of its own, the
/// multipliers are a fixed reference: only the menu's own modes apply, and
/// the rest is hidden, as darktable locks it (_update_controls_lock)
struct WhiteBalanceControls: View {
  let model: EditorModel
  let module: ModuleState
  /// View > Show Hidden Settings is on
  let showHidden: Bool
  /// in the Adjust panel: the menu, temperature and tint only. the
  /// fine-tuning and the multipliers stay with the module
  var essentials = false
  /// the Adjust control opened from the search a moment ago, highlighted
  var highlighted: Adjust.Control? = nil
  /// while the list fills: how many of the menu, temperature and tint
  /// show yet, as a sub-group's rows go in a few a frame. nil: all
  var rows: Int? = nil
  @State private var showsMultipliers: Bool?
  @State private var temperatureHold = SliderHold()
  @State private var tintHold = SliderHold()
  @State private var tuningHold = SliderHold()

  /// the menu's choices: a camera preset at any fine-tuning is one entry
  enum Choice: Hashable {
    case asShot, daylight, custom
    case camera(Int)
  }

  var body: some View {
    if let wb = model.whiteBalance {
      let others = model.others(consultedBy: module.info.op)
      let adapted = ParamRules.colorCalibrationAdapts(image: model.image, others: others)
      let (preset, stored) = module.whiteBalance
      let applied = wb.applied(preset: preset, stored: stored)
      let mode = wb.mode(preset: preset, stored: stored)

      let rows = rows ?? .max
      if rows > 0 {
        menu(wb, mode: mode, adapted: adapted, others: others)
          .modifier(SettingHighlight(on: highlighted == .whiteBalancePreset))
      }

      // what the hidden settings say when Show Hidden Settings shows them
      let lock = adapted ? ParamRules.colorCalibrationSetsWhiteBalance : nil
      if lock == nil || showHidden {
        Group {
          if !essentials, case .camera(let position, let tuning) = mode,
             let camera = wb.presets.first(where: { $0.position == position }), camera.tunable {
            fineTune(wb, camera, tuning: tuning)
          }
          if wb.convertible {
            let (temperature, tint) = model.temperatureAndTint(of: applied, in: wb)
            if rows > 1 {
              temperatureSlider(wb, temperature: temperature, tint: tint)
                .modifier(SettingHighlight(on: highlighted == .temperature))
            }
            if rows > 2 {
              tintSlider(wb, temperature: temperature, tint: tint)
                .modifier(SettingHighlight(on: highlighted == .tint))
            }
          }
          if !essentials { multipliers(wb, applied: applied) }
        }
        .disabled(lock != nil)
        if let lock {
          Text(lock)
            .font(.caption)
            .foregroundStyle(.readableSecondary)
        }
      }
    }
  }

  // MARK: the menu

  private func menu(_ wb: WhiteBalance, mode: WhiteBalance.Mode, adapted: Bool,
                    others: [String: [ParamRules.OtherModule]]) -> some View {
    let selected: Choice = switch mode {
    case .asShot: .asShot
    case .daylight: .daylight
    case .custom: .custom
    case .camera(let position, _): .camera(position)
    }
    return Picker("Preset", selection: Binding(
      get: { selected },
      set: { choice in
        if adapted, case .camera = choice { return }
        pick(choice, in: wb, from: mode, others: others)
      })) {
      Text("As Shot").tag(Choice.asShot)
      // darktable's "camera reference": named apart from the camera's own
      // Daylight preset, which most cameras list too
      Text("Camera Reference").tag(Choice.daylight)
      Text("Custom").tag(Choice.custom)
      if !wb.presets.isEmpty {
        // grayed out, not hidden, while color calibration adapts: a menu
        // keeps its items in place (temperature.c _update_controls_lock),
        // and each says what to change
        let offer = ParamRules.cameraPresetOffer(image: model.image, others: others)
        Section("Camera Presets") {
          ForEach(wb.presets) { camera in
            let item = Text(DisplayText.title(camera.name)).tag(Choice.camera(camera.position))
            if case .unavailable(let why) = offer {
              item.selectionDisabled().help(why)
            } else {
              item
            }
          }
        }
      }
    }
    .help("What to balance the colors for: the camera's setting, the camera reference (D65 daylight), which color calibration adapts from, your own temperature and tint, or one of the camera's presets.")
    .readableLabel()
  }

  private func pick(_ choice: Choice, in wb: WhiteBalance, from current: WhiteBalance.Mode,
                    others: [String: [ParamRules.OtherModule]]) {
    let mode: WhiteBalance.Mode = switch choice {
    case .asShot: .asShot
    case .daylight: .daylight
    case .custom: .custom
    case .camera(let position):
      .camera(position: position, tuning: wb.presets.first { $0.position == position }?.neutralTuning ?? 0)
    }
    guard mode != current, var values = wb.values(for: mode, custom: model.customWhiteBalance) else { return }
    // temperature.c _update_preset(): leaving the camera reference for the
    // camera's own white balance prepares it for color calibration if that
    // adapts
    let fromCamera = switch mode {
    case .asShot, .camera: true
    case .daylight, .custom: false
    }
    if current == .daylight, fromCamera {
      values["late_correction"] = ParamRules.colorCalibrationIsActive(image: model.image, others: others) ? 1 : 0
    }
    model.set(module, values, action: "White Balance", focus: !essentials)
  }

  // MARK: sliders

  private func fineTune(_ wb: WhiteBalance, _ camera: WhiteBalance.CameraPreset, tuning: Int) -> some View {
    let range = camera.tuningRange
    let set = { (value: Double) -> Bool in
      let tuning = Int(value.rounded()).held(to: range)
      guard let values = wb.values(for: .camera(position: camera.position, tuning: tuning), custom: []) else {
        return false
      }
      model.set(module, values, action: "Fine-Tune", focus: !essentials)
      return true
    }
    return labeledSlider("Fine-tune", value: Double(tuning), format: ValueFormat(fractionLength: 0),
                         range: Double(range.lowerBound)...Double(range.upperBound),
                         step: SliderStops.step(for: Double(range.lowerBound)...Double(range.upperBound)),
                         slider: Binding(get: { Double(tuning) }, set: { _ = set($0) }), hold: tuningHold,
                         commit: set)
      .help("The camera's fine-tuning of this preset, as set on the camera.")
  }

  // the slider moves in mireds, the reciprocal of kelvin: a step changes
  // the color about as much anywhere on it, where kelvin crowds the warm
  // end into a sliver (darktable steps its slider by mireds too)
  private func temperatureSlider(_ wb: WhiteBalance, temperature: Double, tint: Double) -> some View {
    let set = { (kelvin: Double) -> Bool in
      let kelvin = kelvin.held(to: WhiteBalance.temperatures)
      return setTemperature(wb, kelvin, tint, action: "Temperature")
    }
    let mireds = -1e6 / WhiteBalance.temperatures.lowerBound ... -1e6 / WhiteBalance.temperatures.upperBound
    return VStack(alignment: .leading, spacing: 0) {
      labeledSlider("Temperature", value: temperature, format: ValueFormat(fractionLength: 0, unit: "K"), unit: "K",
                    range: mireds, slider: Binding(get: { -1e6 / temperature }, set: { _ = set(-1e6 / $0) }),
                    hold: temperatureHold, commit: set)
      ends("Cool", "Warm")
    }
    .help("The color temperature of the light, in kelvin: higher balances for bluer light and warms the image.")
  }

  // green on the left and magenta on the right, as Lightroom and Photos
  // have it, on Lightroom's signed scale: 0 at darktable's neutral tint of
  // 1, magenta positive (WhiteBalance.signedTint). the stored value stays
  // darktable's multiplier
  private func tintSlider(_ wb: WhiteBalance, temperature: Double, tint: Double) -> some View {
    let set = { (signed: Double) -> Bool in
      model.setTint(module, wb, temperature: temperature, signed: signed, focus: !essentials)
    }
    let shown = WhiteBalance.signedTint(tint)
    let slider = WhiteBalance.signedTintSlider
    // a value typed past the everyday span stretches the slider to it
    let span = tintHold.span ?? min(slider.lowerBound, shown)...max(slider.upperBound, shown)
    return VStack(alignment: .leading, spacing: 0) {
      labeledSlider("Tint", value: shown, format: WhiteBalance.signedTintFormat(), range: span,
                    slider: Binding(get: { shown }, set: { _ = set($0) }), hold: tintHold, commit: set)
      ends("Green", "Magenta")
    }
    .contextMenu {
      // hidden, not dimmed, when there is nothing to reset
      if tint != WhiteBalance.neutralTint {
        Button("Reset to Default") { _ = set(0) }
      }
    }
    .help("Corrects a green or magenta cast: 0 is neutral, negative adds green, positive adds magenta.")
  }

  private func setTemperature(_ wb: WhiteBalance, _ temperature: Double, _ tint: Double, action: String) -> Bool {
    model.setWhiteBalance(module, wb, temperature: temperature, tint: tint, action: action, focus: !essentials)
  }

  /// the multipliers themselves, under a disclosure: open while hidden
  /// settings are shown, or where there is no temperature to show
  @ViewBuilder
  private func multipliers(_ wb: WhiteBalance, applied: [Double]) -> some View {
    let names = model.image.contains(.bayer4)
      ? ["Red", "Green", "Blue", "Fourth channel"] : ["Red", "Green", "Blue"]
    let sliders = ForEach(Array(names.enumerated()), id: \.offset) { c, name in
      if let f = module.field(named: WhiteBalance.channels[c]) {
        FieldControl(field: shown(f, as: applied[c]), choices: [], label: name) { value in
          // the others as processing applies them, and the mode set by
          // hand (temperature.c gui_changed)
          var values = WhiteBalance.values(preset: WhiteBalance.Stored.user, applied)
          values[WhiteBalance.channels[c]] = value
          model.customWhiteBalance = WhiteBalance.channels.map { values[$0] ?? .nan }
          model.set(module, values, action: "White Balance", focus: !essentials)
        }
      }
    }
    if wb.convertible {
      SettingsDisclosure(title: "Channel multipliers",
                         help: "The gain on each of the sensor's color channels, which temperature and tint set.",
                         isExpanded: Binding(get: { showsMultipliers ?? showHidden }, set: { showsMultipliers = $0 })) {
        sliders
      }
    } else {
      sliders
    }
  }

  /// a multiplier as the image has it, which is what a change starts from.
  /// As Shot and Camera Reference leave the stored one alone, and it can be
  /// another photo's, pasted with its edit (temperature.c gui_update)
  private func shown(_ field: FieldState, as applied: Double) -> FieldState {
    guard Float(applied) != Float(field.value) else { return field }
    let shown = FieldState(field.info)
    shown.value = applied
    return shown
  }

  private func labeledSlider(_ label: String, value: Double, format: ValueFormat, unit: String? = nil,
                             range: ClosedRange<Double>, step: Double? = nil, slider: Binding<Double>,
                             hold: SliderHold, commit: @escaping (Double) -> Bool) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      LabeledContent(label) {
        HStack(spacing: 2) {
          // a value the camera cannot represent is refused with a beep
          ValueField(label: label, value: value, format: format, accept: commit)
            .frame(width: 64)
          if let unit { Text(unit).foregroundStyle(.readableSecondary) }
        }
      }
      .readableLabel()
      HeldSlider(label: label, value: slider, range: range, step: step, span: range, hold: hold)
      .labelsHidden()
      .tint(.neutralControl)
    }
  }

  /// what each end of a slider does to the image
  private func ends(_ low: String, _ high: String) -> some View {
    HStack {
      Text(low)
      Spacer()
      Text(high)
    }
    .font(.caption2)
    .foregroundStyle(.readableSecondary)
    .accessibilityHidden(true)
  }
}

extension ModuleState {
  /// temperature's settings as they are stored
  var whiteBalance: (preset: Int, stored: [Double]) {
    (WhiteBalance.preset(field(named: "preset")?.value), WhiteBalance.channels.map { field(named: $0)?.value ?? 1 })
  }
}

extension WhiteBalance {
  /// the multipliers processing applies for the module's settings
  @MainActor func applied(in module: ModuleState) -> [Double] {
    let (preset, stored) = module.whiteBalance
    return applied(preset: preset, stored: stored)
  }
}

extension EditorModel {
  /// white balance set to light of a temperature and a tint, as its
  /// sliders set it. false, and nothing set, for light the camera's matrix
  /// cannot represent: it gives a negative or huge multiplier, and the
  /// slider stops short of it
  @discardableResult
  func setWhiteBalance(_ module: ModuleState, _ wb: WhiteBalance, temperature: Double, tint: Double,
                       action: String, focus: Bool = true) -> Bool {
    let values = wb.values(temperature: temperature, tint: tint)
    let coefficients = WhiteBalance.channels.map { values[$0] ?? .nan }
    guard WhiteBalance.storable(coefficients) else { return false }
    setTemperature(temperature, tint: tint, coefficients: coefficients)
    set(module, values, action: action, focus: focus)
    return true
  }

  /// the tint slider or its field set to a value on the signed scale,
  /// held to darktable's limits
  @discardableResult
  func setTint(_ module: ModuleState, _ wb: WhiteBalance, temperature: Double, signed: Double,
               focus: Bool = true) -> Bool {
    let tint = WhiteBalance.tint(signed: signed).held(to: WhiteBalance.tints)
    return setWhiteBalance(module, wb, temperature: temperature, tint: tint, action: "Tint", focus: focus)
  }
}
