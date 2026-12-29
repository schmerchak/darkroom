import AppKit
import DarktableKit
import SwiftUI

/// the bar under the photo or the grid: at the left which of them is shown and
/// the photos' order, in the middle the photo's stars, color label and flags, as
/// Lightroom's, with its settings to copy, and at the right the zoom and the photo before the edit, or
/// the size of the grid's photos. a view of its own, not a toolbar: a change in
/// the window's toolbar stalled the main thread 15-25 ms (F85). all gray but the label:
/// color beside the photo misleads the eye
struct BottomBar: View {
  let model: EditorModel
  @State private var hasRoom = false

  /// the two buttons of the copied settings leave the sides as much as they have
  /// in the narrowest bar. without them there is the Edit menu
  private static let roomy = 460 + ModuleHeader.slotWidth * 2 + 16

  var body: some View {
    VStack(spacing: 0) {
      Divider()
      HStack(spacing: 16) {
        // each side as wide as the other, so that the marks stay in the middle
        // it all fits a photo area of 460 points, the least there is
        BarStart(model: model).frame(maxWidth: .infinity, alignment: .leading)
        MarkControls(model: model, copies: hasRoom)
        ZStack {
          if model.gridShown {
            SizeSlider(model: model)
          } else {
            PhotoButtons(model: model)
          }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
      }
      .padding(.vertical, 8)
      // the canvas beside the inspector gets no narrower than this
      .padding(.horizontal, 16)
      .frame(maxWidth: .infinity)
    }
    .onGeometryChange(for: Bool.self) { $0.size.width >= Self.roomy } action: { hasRoom = $0 }
    .background(Color(nsColor: .windowBackgroundColor))
  }
}

/// the zoom, in its menu alone where there is no room for more, the photo
/// before the edit, and the filmstrip. not in a ViewThatFits: at each step of a
/// panel's slide that makes both ways to lay it out anew, half the layout's time
private struct PhotoButtons: View {
  let model: EditorModel
  @State private var fits = true
  /// with the whole zoom control
  @State private var needed = 0.0

  /// with the menu alone: three slots and the gaps
  private static let least = ModuleHeader.slotWidth * 3 + 8 * 2

  var body: some View {
    HStack(spacing: 8) {
      if fits { ZoomControl(model: model) } else { ZoomMenu(model: model, symbol: "ellipsis", title: "More") }
      BeforeButton(model: model)
      FilmstripButton(model: model)
    }
    .fixedSize()
    .onGeometryChange(for: Double.self) { $0.size.width } action: { if fits { needed = $0 } }
    .frame(minWidth: Self.least, maxWidth: .infinity, alignment: .trailing)
    .onGeometryChange(for: Bool.self) { [needed] in $0.size.width >= needed } action: { fits = $0 }
  }
}

/// how many are selected stays in the narrowest bar too, as that many a key
/// marks: the rest is in the View menu
private struct BarStart: View {
  let model: EditorModel

  var body: some View {
    if let count = model.severalSelected {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          HStack(spacing: 4) { buttons }
          SelectedCount(count: count)
        }
        HStack(spacing: 8) {
          ViewButtons(model: model)
          SelectedCount(count: count)
        }
        SelectedCount(count: count)
      }
    } else {
      HStack(spacing: 4) { buttons }
    }
  }

  @ViewBuilder private var buttons: some View {
    ViewButtons(model: model)
    SortMenu(model: model)
  }
}

private struct SelectedCount: View {
  let count: Int

  var body: some View {
    Text("\(count.formatted()) Selected")
      .font(.subheadline)
      .monospacedDigit()
      .foregroundStyle(.readableSecondary)
      .lineLimit(1)
      .fixedSize()
  }
}

/// not there without a photo to mark. they keep their place, so that the bar
/// is not laid out again
private struct MarkControls: View {
  let model: EditorModel
  let copies: Bool

  var body: some View {
    let canMark = model.canMark
    HStack(spacing: 16) {
      StarsControl(current: model.marks)
      LabelControl(current: model.marks)
      FlagsControl(model: model)
      if copies { CopySettingsControls(model: model) }
    }
    .fixedSize()
    .opacity(canMark ? 1 : 0)
    .disabled(!canMark)
    .allowsHitTesting(canMark)
    .accessibilityHidden(!canMark)
  }
}

/// the grids, and one photo: the one shown is filled
private struct ViewButtons: View {
  let model: EditorModel

  var body: some View {
    HStack(spacing: 0) {
      ForEach(PhotoGridLayout.Style.allCases, id: \.self) { style in
        let on = model.gridShown && model.gridStyle == style
        Button { model.showGrid(style) } label: { TwoSymbols(on: on, style.symbol + ".fill", style.symbol) }
          .help(style.title, model.shortcut(for: style))
          .accessibilityLabel(style.title)
          .accessibilityAddTraits(on ? .isSelected : [])
      }
      Button { model.openInGrid(nil) } label: { TwoSymbols(on: !model.gridShown, "photo.fill", "photo") }
        .disabled(model.gridShown && !model.hasSelection)
        .help("Detail", .detail)
        .accessibilityLabel("Detail")
        .accessibilityAddTraits(model.gridShown ? [] : .isSelected)
    }
    .buttonStyle(SlotButtonStyle())
  }
}

private struct SortMenu: View {
  let model: EditorModel

  var body: some View {
    Menu { SortItems(model: model) } label: { Image(systemName: "arrow.up.arrow.down") }
      .menuStyle(.button)
      .buttonStyle(SlotButtonStyle())
      .menuIndicator(.hidden)
      .fixedSize()
      .help("Sort By")
      .accessibilityLabel("Sort By")
      .accessibilityValue(model.library.order.key.title)
  }
}

/// what the photos are sorted by, and which way
struct SortItems: View {
  let model: EditorModel

  var body: some View {
    let order = model.library.order
    ForEach(PhotoOrder.Key.allCases, id: \.self) { key in
      Toggle(key.title, isOn: Binding(get: { order.key == key }, set: { _ in model.sort(by: order.by(key)) }))
    }
    Divider()
    ForEach([false, true], id: \.self) { descending in
      Toggle(order.title(descending: descending),
             isOn: Binding(get: { order.descending == descending }, set: { _ in model.sort(by: PhotoOrder(key: order.key, descending: descending)) }))
    }
  }
}

/// how high the grid's rows are
private struct SizeSlider: View {
  let model: EditorModel

  var body: some View {
    Slider(value: Binding(get: { model.gridHeight }, set: { model.setGrid(height: $0) }), in: PhotoGridLayout.heights) { editing in
      if !editing { model.keepGridHeight() }
    }
    .controlSize(.small)
    // neutral, beside the photos
    .tint(.neutralControl)
    .frame(minWidth: 48, idealWidth: 128, maxWidth: 128)
    .help("Thumbnail Size")
    .accessibilityLabel("Thumbnail Size")
  }
}

/// one of two symbols, both in place all along: with another symbol the whole
/// bar was laid out again, about 20 ms of the main thread at each step to a
/// photo with other marks
private struct TwoSymbols: View {
  let on: Bool
  let filled, empty: String

  init(on: Bool, _ filled: String, _ empty: String) { (self.on, self.filled, self.empty) = (on, filled, empty) }

  var body: some View {
    ZStack {
      Image(systemName: filled).opacity(on ? 1 : 0)
      Image(systemName: empty).opacity(on ? 0 : 1)
    }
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
          TwoSymbols(on: star <= stars, "star.fill", "star")
        }
        .buttonStyle(SlotButtonStyle())
      }
    }
    .help(Shortcut.tooltip("Rate the photo", PhotoMarks.shortcut(stars: PhotoMarks.ratings.lowerBound), to: PhotoMarks.shortcut(stars: PhotoMarks.ratings.upperBound)))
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
  let model: EditorModel

  var body: some View {
    HStack(spacing: 0) {
      button(.pick)
      button(.reject)
    }
  }

  private func button(_ flag: PhotoFlag) -> some View {
    let on = model.marks.marks.flag == flag
    return Button { model.flag(model.marks.clicked(flag)) } label: {
      TwoSymbols(on: on, flag.symbol(on: true), flag.symbol(on: false))
    }
      .buttonStyle(SlotButtonStyle())
      .help(flag.title, model.shortcut(for: flag))
      .accessibilityLabel(flag.title)
      .accessibilityAddTraits(on ? .isSelected : [])
  }
}

/// a circle in the label's color, which opens the menu of them
private struct LabelControl: View {
  let current: CurrentMarks
  @Environment(\.accessibilityDifferentiateWithoutColor) private var isLettered

  var body: some View {
    let label = current.marks.label
    Menu {
      LabelItems(label: label) { current.set($0) }
    } label: {
      TwoSymbols(on: label != nil, label?.symbol(isLettered: isLettered) ?? "circle.fill", "circle")
        .labelColor(label, isLettered, none: .readableSecondary)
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
struct LabelItems: View {
  let label: ColorLabel?
  let set: (ColorLabel?) -> Void

  var body: some View {
    Toggle("None", isOn: Binding(get: { label == nil }, set: { _ in set(nil) }))
    ForEach(ColorLabel.allCases, id: \.self) { l in
      Toggle(isOn: Binding(get: { label == l }, set: { _ in set(l) })) {
        Label { Text(l.title) } icon: { Image(nsImage: l.swatch) }
      }
    }
  }
}

/// Fit and 100%, the one the photo is at pressed in, and a menu of the rest
private struct ZoomControl: View {
  let model: EditorModel

  var body: some View {
    let zoom = model.zoomState
    HStack(spacing: 0) {
      Toggle("Fit", isOn: Binding(get: { zoom.isFit }, set: { _ in model.zoomToFit() }))
        .help("Zoom to Fit", .zoomToFit)
      Toggle("100%", isOn: Binding(get: { zoom.isActualSize }, set: { _ in model.actualSize() }))
        .help("Actual Size", .actualSize)
      ZoomMenu(model: model, symbol: "chevron.up.chevron.down", title: "Zoom")
    }
    .toggleStyle(.button)
    .buttonStyle(.accessoryBar)
    .disabled(!zoom.hasImage)
  }
}

private struct ZoomMenu: View {
  let model: EditorModel
  let symbol: String
  let title: String

  var body: some View {
    let zoom = model.zoomState
    Menu {
      Toggle("Fit", isOn: Binding(get: { zoom.isFit }, set: { _ in model.zoomToFit() }))
      Divider()
      ForEach(CanvasZoom.stops, id: \.self) { stop in
        Toggle(ZoomState.title(stop: stop),
               isOn: Binding(get: { zoom.stop == stop }, set: { _ in model.zoom(toStop: stop) }))
          .disabled(!zoom.allows(stop: stop))
      }
    } label: {
      Image(systemName: symbol)
    }
    .menuStyle(.button)
    .buttonStyle(SlotButtonStyle())
    .menuIndicator(.hidden)
    .fixedSize()
    .help(title)
    .accessibilityLabel(title)
  }
}

private struct BeforeButton: View {
  let model: EditorModel

  var body: some View {
    let on = model.before.shown
    Button { model.toggleBefore() } label: {
      Image(systemName: on ? "square.lefthalf.filled" : "square.split.2x1")
    }
    .buttonStyle(SlotButtonStyle())
    .disabled(!model.canShowBefore)
    .help("Before/After", .beforeAfter)
    .accessibilityLabel("Before/After")
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}

private struct FilmstripButton: View {
  let model: EditorModel

  var body: some View {
    let on = model.filmstripShown
    Button { model.toggleFilmstrip() } label: {
      TwoSymbols(on: on, "inset.filled.bottomthird.rectangle", "rectangle")
    }
    .buttonStyle(SlotButtonStyle())
    .help("\(on ? "Hide" : "Show") Filmstrip", .filmstrip)
    .accessibilityLabel("Filmstrip")
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}

/// in the Image menu: the flags, Rating and Color Label. their plain keys do
/// not reach the menu while a text field is being typed in. a view of its
/// own, so that a mark updates these and not every command
struct MarkCommandItems: View {
  let model: EditorModel
  @AppStorage(EditorModel.autoAdvanceKey) private var advances = true

  var body: some View {
    Group {
      item(.pick)
      item(.reject)
      Button(PhotoFlag.none.title) { model.flag(PhotoFlag.none) }
        .keyboardShortcut(model.shortcut(for: .none))
      Menu("Rating") { RatingItems(model: model, only: nil, hasKeys: true) }
      Menu("Color Label") { LabelItems(label: model.marks.marks.label) { model.marks.set($0) } }
    }
    .disabled(!model.canMark)
    // not grayed out with the flags: it is a setting
    Toggle("Auto-Advance", isOn: $advances)
  }

  private func item(_ flag: PhotoFlag) -> some View {
    Toggle(flag.title, isOn: Binding(get: { model.marks.marks.flag == flag }, set: { _ in model.flag(flag) }))
      .keyboardShortcut(model.shortcut(for: flag))
  }
}

/// with a checkmark on the photo's. `only` as in EditorModel.targets
struct RatingItems: View {
  let model: EditorModel
  let only: Int?
  let hasKeys: Bool

  var body: some View {
    let stars = model.marks(of: only).stars
    ForEach(PhotoMarks.ratings, id: \.self) { n in
      Toggle(PhotoMarks.title(stars: n), isOn: Binding(get: { stars == n }, set: { _ in model.mark(only) { $0.rate(n, only: only) } }))
        .keyboardShortcut(hasKeys ? PhotoMarks.shortcut(stars: n) : nil)
    }
  }
}

/// over the photo while the bar is hidden: what a key just did, for a
/// second. set as the canvas's prompts are
struct MarkBadge: View {
  let current: CurrentMarks
  @Environment(\.accessibilityDifferentiateWithoutColor) private var isLettered

  var body: some View {
    ZStack {
      if let badge = current.badge {
        HStack(spacing: 8) {
          if let content = badge.content { self.content(content) }
          if badge.photos > 1 {
            Text("\(badge.photos.formatted()) \(badge.content == nil ? "Selected" : "Photos")").monospacedDigit()
          }
        }
          .font(.title3)
          .padding(.horizontal, 16)
          .padding(.vertical, 8)
          .overlayPanel()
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
        Image(systemName: label?.symbol(isLettered: isLettered) ?? "circle")
          .labelColor(label, isLettered, none: .primary)
      }
    }
  }
}

extension PhotoMarks {
  static func title(stars: Int) -> String {
    switch stars {
    case 0: "No Stars"
    case 1: "1 Star"
    default: "\(stars) Stars"
    }
  }
}

extension PhotoFlag {
  func symbol(on: Bool) -> String {
    (self == .reject ? "flag.slash" : "flag") + (on ? ".fill" : "")
  }
}

private extension View {
  /// for a label's symbol: the letter's color comes first, if it has one
  func labelColor(_ label: ColorLabel?, _ isLettered: Bool, none: some ShapeStyle) -> some View {
    let color = label.map { AnyShapeStyle($0.color) } ?? AnyShapeStyle(none)
    return foregroundStyle(label != nil && isLettered ? AnyShapeStyle(.black) : color, color)
  }
}

extension ColorLabel {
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
