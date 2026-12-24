import AppKit
import DarktableKit
import SwiftUI

/// color harmonizer's anchor hue, in degrees on darktable's RYB wheel: the
/// number to type, and a slider whose track shows each degree's hue as the
/// module paints it (AnchorHue.track). VoiceOver and the keyboard get a
/// standard slider
struct AnchorHueControl: View {
  let label: String
  /// the stored UCS hue
  let value: Double
  let set: (Double) -> Void
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.heldControls) private var controls
  @State private var hold = SliderHold()
  /// false again too when the drag is taken away and never ends
  @GestureState private var pressed = false

  private var degrees: Double { Double(AnchorHue.applied(stored: value)) }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      LabeledContent(label) {
        if isEnabled {
          HStack(spacing: 2) {
            ValueField(label: label, value: degrees, format: ValueFormat(fractionLength: 0, unit: "°")) {
              setDegrees($0.truncatingRemainder(dividingBy: 360) + ($0 < 0 ? 360 : 0))
            }
            .frame(width: 64)
            Text("°").foregroundStyle(.readableSecondary).accessibilityHidden(true)
          }
        } else {
          Text(AnchorHue.format(stored: value)).monospacedDigit().foregroundStyle(.readableTertiary)
        }
      }
      .readableLabel()
      track
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityRepresentation {
          Slider(value: Binding(get: { degrees }, set: { setDegrees($0.rounded()) }),
                 in: AnchorHue.range, step: 1) { Text(label) }
            .accessibilityValue("\(Int(degrees)) degrees")
        }
    }
  }

  private func setDegrees(_ d: Double) {
    let d = min(max(d.rounded(), AnchorHue.range.lowerBound), AnchorHue.range.upperBound)
    guard d != degrees else { return }
    set(AnchorHue.stored(degrees: d))
  }

  private static let knob = 14.0

  private var track: some View {
    GeometryReader { geo in
      let usable = max(geo.size.width - Self.knob, 1)
      let x = Self.knob / 2 + degrees / AnchorHue.range.upperBound * usable
      ZStack(alignment: .leading) {
        // to the margins, as a slider's track, with each hue where the
        // knob stands for it
        HueTrack(inset: Self.knob / 2 / max(geo.size.width, 1))
          .frame(height: 6)
        let c = AnchorHue.color(stored: value)
        Circle()
          .fill(Color(.sRGB, red: c.r, green: c.g, blue: c.b))
          // a white ring and a dark edge: it stays visible on every hue and
          // on the panel
          .overlay(Circle().strokeBorder(.white, lineWidth: 2))
          .overlay(Circle().strokeBorder(.black.opacity(0.5), lineWidth: 0.5))
          .frame(width: Self.knob, height: Self.knob)
          .position(x: x, y: geo.size.height / 2)
      }
      .contentShape(.rect)
      .gesture(DragGesture(minimumDistance: 0)
        .updating($pressed) { _, pressed, _ in pressed = true }
        .onChanged { g in
          guard isEnabled else { return }
          if !hold.isHeld { hold.pressed(in: controls) }
          if hold.takes { setDegrees((g.location.x - Self.knob / 2) / usable * AnchorHue.range.upperBound) }
        })
      .onChange(of: pressed) { if !pressed { hold.released() } }
      .onDisappear { hold.released() }
    }
    .frame(height: Self.knob + 2)
  }
}

/// the hues of the RYB wheel as color harmonizer paints them, one stop a
/// degree. no state: it draws once
private struct HueTrack: View, Equatable {
  /// how far in the first and last degree are, as a part of the width
  let inset: Double
  private static let gradient = Gradient(stops: AnchorHue.track.enumerated().map { d, c in
    .init(color: Color(.sRGB, red: c.r, green: c.g, blue: c.b),
          location: Double(d) / AnchorHue.range.upperBound)
  }.filter { $0.location <= 1 })

  var body: some View {
    Capsule()
      .fill(LinearGradient(gradient: Self.gradient, startPoint: UnitPoint(x: inset, y: 0.5),
                           endPoint: UnitPoint(x: 1 - inset, y: 0.5)))
      .overlay(Capsule().strokeBorder(.black.opacity(0.35), lineWidth: 0.5))
  }
}

/// overlay and watermark's alignment: nine toggle-style buttons, one for each
/// point the image or text can be placed at, laid out as they place it
struct PlacementControl: View {
  let label: String
  let value: Double
  let set: (Double) -> Void

  var body: some View {
    let current = Placement(stored: value)
    LabeledContent(label) {
      Grid(horizontalSpacing: 2, verticalSpacing: 2) {
        ForEach(Placement.Row.allCases, id: \.self) { row in
          GridRow {
            ForEach(Placement.Column.allCases, id: \.self) { column in
              let p = Placement(row: row, column: column)
              cell(p, selected: current == p)
            }
          }
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(label)
    }
    .readableLabel()
  }

  /// a toggle-style button: the chosen point filled, as a selected
  /// segment is, and announced as selected
  private func cell(_ p: Placement, selected: Bool) -> some View {
    Button { if !selected { set(p.stored) } } label: {
      Label(p.name, systemImage: p.symbol)
        .labelStyle(.iconOnly)
        .imageScale(.small)
    }
    .buttonStyle(PlacementCell(selected: selected))
    .help(p.name)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// drawn by hand: a bordered prominent button drops its fill while the
/// window is inactive, and the choice then no longer showed
private struct PlacementCell: ButtonStyle {
  let selected: Bool
  /// the chosen point's fill: 3:1 or more on the inspector, light (#f2f2f2)
  /// and dark (#262626), with its white symbol at 4:1 or more. the
  /// selected segment's 0.4 was 2.6:1 on the dark panel
  static let selection = Color(nsColor: NSColor(name: "placementSelection") { appearance in
    let dark = appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]).map {
      [.darkAqua, .vibrantDark].contains($0)
    } ?? false
    return NSColor(white: dark ? 0.5 : 0.4, alpha: 1)
  })

  func makeBody(configuration: Configuration) -> some View {
    Cell(label: configuration.label, selected: selected, pressed: configuration.isPressed)
  }

  private struct Cell<Label: View>: View {
    let label: Label
    let selected: Bool
    let pressed: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
      // the unchosen points' fill, stronger under the pointer and pressed,
      // as the inspector's other icon buttons (ButtonHighlight)
      let phase = ButtonHighlight.phase(hovered: hovered, pressed: pressed, enabled: isEnabled && !selected)
      label
        .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .frame(width: 26, height: 18)
        .background(
          RoundedRectangle(cornerRadius: 4)
            .fill(selected ? AnyShapeStyle(PlacementCell.selection)
                  : AnyShapeStyle(.quaternary.opacity(phase == .pressed ? 2 : phase == .hovered ? 1.5 : 1))))
        .contentShape(.rect)
        .onHover { hovered = $0 }
        .opacity(isEnabled ? 1 : 0.45)
    }
  }
}
