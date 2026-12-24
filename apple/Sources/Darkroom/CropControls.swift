import DarktableKit
import SwiftUI

/// crop's aspect ratio: darktable's list as a menu, and the box turned
/// between landscape and portrait, as darktable's combobox and the flip
/// button on it do (crop.c gui_init). each change is one step of undo
struct CropAspectControls: View {
  let model: EditorModel
  let module: ModuleState

  var body: some View {
    let d = module.field(named: "ratio_d")?.value ?? 0
    let n = module.field(named: "ratio_n")?.value ?? 0
    let preset = CropAspect.preset(d: d, n: n)
    Picker("Aspect", selection: Binding(
      get: { preset?.id ?? Self.custom },
      set: { id in
        guard let chosen = CropAspect.presets.first(where: { $0.id == id }) else { return }
        model.setCropAspect(module, chosen)
      })) {
      ForEach(CropAspect.presets.prefix(2)) { Text($0.name).tag($0.id) }
      Divider()
      ForEach(CropAspect.presets.dropFirst(2)) { Text($0.name).tag($0.id) }
      // a ratio not in the list: a camera's own (crop.c:957)
      if preset == nil {
        Divider()
        Text(CropAspect.customName(d: d, n: n)).tag(Self.custom)
      }
    }
    .help("The shape the crop keeps as its edges move")
    .readableLabel()
    // freehand and square have no orientation: hidden, not dimmed
    if CropAspect.turns(d: d, n: n) {
      let portrait = CropAspect.portrait(d: d, input: model.cropInput ?? (1, 1))
      Picker("Orientation", selection: Binding(
        get: { portrait },
        set: { if $0 != portrait { model.turnCrop(module) } })) {
        Text("Landscape").tag(false)
        Text("Portrait").tag(true)
      }
      .pickerStyle(.segmented)
      .help("Turn the crop between landscape and portrait")
      .readableLabel()
    }
  }

  private static let custom = "custom"
}

/// crop mode's angle, as Lightroom's crop tool has it: the straighten
/// tool, the angle typed, and a slider from -45 to 45 degrees, clockwise
/// as it grows (Straighten). a view of its own: during a drag only it
/// updates, not the pane around it
struct CropAngleControls: View {
  let model: EditorModel
  private static let format = ValueFormat(fractionLength: 2)
  @State private var hold = SliderHold()

  var body: some View {
    let angle = model.cropAngle
    VStack(alignment: .leading, spacing: 2) {
      LabeledContent("Angle") {
        HStack(spacing: 6) {
          Toggle(isOn: Binding(get: { model.straightening }, set: { model.straightening = $0 })) {
            Label("Straighten", systemImage: "level")
          }
          .toggleStyle(.button)
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .help("Draw a line along the horizon to level it (or hold Command and drag)")
          HStack(spacing: 2) {
            ValueField(label: "Angle", value: angle, format: Self.format) { model.setCropAngle($0) }
              .frame(width: 64)
            Text("°").foregroundStyle(.readableSecondary).accessibilityHidden(true)
          }
        }
      }
      .readableLabel()
      HeldSlider(label: "Angle", value: Binding(get: { angle }, set: { model.setCropAngle($0) }),
                 range: Straighten.range, span: Straighten.range, hold: hold) { model.angleDragging($0) }
      .labelsHidden()
      .tint(.neutralControl)
    }
  }
}
