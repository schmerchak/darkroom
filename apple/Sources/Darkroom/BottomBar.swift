import AppKit
import DarktableKit
import SwiftUI

/// the bar under the canvas: the photo's stars, color label and flags, as
/// Lightroom's. a view of its own, not a toolbar: a change in the window's
/// toolbar stalled the main thread 15-25 ms (F85). all gray but the label:
/// color beside the photo misleads the eye
struct BottomBar: View {
  let model: EditorModel

  var body: some View {
    VStack(spacing: 0) {
      Divider()
      HStack(spacing: 16) {
        StarsControl(current: model.marks)
        LabelControl(current: model.marks)
        FlagsControl(current: model.marks)
      }
      .padding(.vertical, 8)
      // the canvas beside the inspector gets no narrower than this
      .padding(.horizontal, 16)
      .frame(maxWidth: .infinity)
    }
    .background(Color(nsColor: .windowBackgroundColor))
  }
}

/// a click gives that many stars; on the last one given, none
private struct StarsControl: View {
  let current: CurrentMarks

  var body: some View {
    let stars = current.marks.stars
    HStack(spacing: 0) {
      ForEach(1...PhotoMarks.ratings.upperBound, id: \.self) { star in
        Button { current.click(star: star) } label: {
          Image(systemName: star <= stars ? "star.fill" : "star")
        }
        .buttonStyle(SlotButtonStyle())
      }
    }
    .help("Rate the photo (0 to 5)")
    .accessibilityElement()
    .accessibilityLabel("Rating")
    .accessibilityValue(PhotoMarks.title(stars: stars))
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment: current.rate(stars + 1)
      case .decrement: current.rate(stars - 1)
      @unknown default: break
      }
    }
  }
}

private struct FlagsControl: View {
  let current: CurrentMarks

  var body: some View {
    HStack(spacing: 0) {
      button(.pick)
      button(.reject)
    }
  }

  private func button(_ flag: PhotoFlag) -> some View {
    let on = current.marks.flag == flag
    return Button { current.click(flag: flag) } label: { Image(systemName: flag.symbol(on: on)) }
      .buttonStyle(SlotButtonStyle())
      .help("\(flag.title) (\(flag.key.uppercased()))")
      .accessibilityLabel(flag.title)
      .accessibilityAddTraits(on ? .isSelected : [])
  }
}

/// a circle in the label's color, which opens the menu of them
private struct LabelControl: View {
  let current: CurrentMarks

  var body: some View {
    let label = current.marks.label
    Menu {
      LabelItems(current: current)
    } label: {
      Image(systemName: label == nil ? "circle" : "circle.fill")
        .foregroundStyle(label.map { AnyShapeStyle($0.color) } ?? AnyShapeStyle(.readableSecondary))
    }
    .menuStyle(.button)
    .buttonStyle(SlotButtonStyle())
    .menuIndicator(.hidden)
    .fixedSize()
    .help("Color Label")
    .accessibilityLabel("Color Label")
    .accessibilityValue(label?.title ?? "None")
  }
}

/// none and the five, with a checkmark on the photo's
private struct LabelItems: View {
  let current: CurrentMarks

  var body: some View {
    let label = current.marks.label
    Toggle("None", isOn: Binding(get: { label == nil }, set: { _ in current.set(nil) }))
    ForEach(ColorLabel.allCases, id: \.self) { l in
      Toggle(isOn: Binding(get: { label == l }, set: { _ in current.set(l) })) {
        Label { Text(l.title) } icon: { Image(nsImage: l.swatch) }
      }
    }
  }
}

/// in the Image menu: the flags, Rating and Color Label. their plain keys do
/// not reach the menu while a text field is being typed in. a view of its
/// own, so that a mark updates these and not every command
struct MarkCommandItems: View {
  let model: EditorModel

  var body: some View {
    let stars = model.marks.marks.stars
    Group {
      item(.pick)
      item(.reject)
      Button(PhotoFlag.none.title) { model.mark { $0.set(PhotoFlag.none) } }
        .keyboardShortcut(KeyEquivalent(PhotoFlag.none.key), modifiers: [])
      Menu("Rating") {
        ForEach(PhotoMarks.ratings, id: \.self) { n in
          Toggle(PhotoMarks.title(stars: n), isOn: Binding(get: { stars == n }, set: { _ in model.mark { $0.rate(n) } }))
            .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: [])
        }
      }
      Menu("Color Label") { LabelItems(current: model.marks) }
    }
    .disabled(!model.canMark)
  }

  private func item(_ flag: PhotoFlag) -> some View {
    // in crop mode X is Swap Crop Orientation's
    let key = flag == .reject && model.cropping ? nil : KeyboardShortcut(KeyEquivalent(flag.key), modifiers: [])
    return Toggle(flag.title, isOn: Binding(get: { model.marks.marks.flag == flag }, set: { _ in model.mark { $0.set(flag) } }))
      .keyboardShortcut(key)
  }
}

/// over the photo while the bar is hidden: what a key just did, for a
/// second. set as the canvas's prompts are
struct MarkBadge: View {
  let current: CurrentMarks

  var body: some View {
    ZStack {
      if let badge = current.badge {
        content(badge.content)
          .font(.title3)
          .padding(.horizontal, 16)
          .padding(.vertical, 8)
          .background(OverlayBackground(), in: .rect(cornerRadius: 12))
          .environment(\.colorScheme, .dark)
          .padding(.bottom, 16)
          .transition(.asymmetric(insertion: .identity, removal: .opacity))
          .accessibilityElement(children: .combine)
          .task(id: badge) {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { withAnimation { current.dismiss(badge) } }
          }
      }
    }
    .allowsHitTesting(false)
  }

  @ViewBuilder private func content(_ content: CurrentMarks.Badge.Content) -> some View {
    switch content {
    case .stars(let stars):
      HStack(spacing: 4) {
        ForEach(1...PhotoMarks.ratings.upperBound, id: \.self) { Image(systemName: $0 <= stars ? "star.fill" : "star") }
      }
      .accessibilityLabel(PhotoMarks.title(stars: stars))
    case .flag(let flag):
      Label(flag.state, systemImage: flag.symbol(on: flag != .none))
    case .label(let label):
      Label {
        Text(label?.title ?? "No Label")
      } icon: {
        Image(systemName: label == nil ? "circle" : "circle.fill")
          .foregroundStyle(label.map { AnyShapeStyle($0.color) } ?? AnyShapeStyle(.primary))
      }
    }
  }
}

private extension PhotoMarks {
  static func title(stars: Int) -> String {
    switch stars {
    case 0: "No Stars"
    case 1: "1 Star"
    default: "\(stars) Stars"
    }
  }
}

private extension PhotoFlag {
  func symbol(on: Bool) -> String {
    (self == .reject ? "flag.slash" : "flag") + (on ? ".fill" : "")
  }
}

private extension ColorLabel {
  var nsColor: NSColor {
    switch self {
    case .red: .systemRed
    case .yellow: .systemYellow
    case .green: .systemGreen
    case .blue: .systemBlue
    case .purple: .systemPurple
    }
  }
  var color: Color { Color(nsColor: nsColor) }

  /// for a menu, which draws a symbol in the text's color
  var swatch: NSImage {
    let image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(paletteColors: [nsColor])) ?? NSImage()
    image.isTemplate = false
    return image
  }
}
