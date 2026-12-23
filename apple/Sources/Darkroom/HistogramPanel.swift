import AppKit
import DarktableKit
import SwiftUI

/// Adjust's histogram, apart from the settings: the panel reads the ends
/// that clip, and only when they change. the shape goes straight to its
/// view, so that a drag's frames redraw nothing else
@MainActor @Observable
final class HistogramModel {
  private(set) var clipping: ClippingEnds = []
  /// Adjust is on screen: nothing is counted otherwise
  @ObservationIgnored private(set) var shown = false
  /// the open image's
  @ObservationIgnored private var live: LiveHistogram?
  /// the last shown: kept for a view made later, and test scripts
  @ObservationIgnored private(set) var reading: LiveHistogram.Reading?
  @ObservationIgnored fileprivate weak var view: HistogramView? {
    didSet { if let reading { view?.show(reading.drawing) } }
  }
  @ObservationIgnored fileprivate var size = CGSize.zero {
    didSet { live?.setSize(size) }
  }

  /// an image was opened. the last one's shape stays until its own comes
  func follow(_ live: LiveHistogram) {
    self.live?.setActive(false)
    self.live = live
    live.setSize(size)
    live.setActive(shown)
  }

  /// `frames`: those on the canvas now, the whole image's and a region's
  func setShown(_ shown: Bool, frames: [UploadedFrame]) {
    guard shown != self.shown else { return }
    self.shown = shown
    live?.setActive(shown)
    if shown, let live { for frame in frames { frame.count(in: live) } }
  }

  func show(_ reading: LiveHistogram.Reading, of live: LiveHistogram?) {
    guard live === self.live else { return }
    self.reading = reading
    view?.show(reading.drawing)
    if clipping != reading.clipping { clipping = reading.clipping }
  }

  /// for test scripts
  var counted: Int { live?.counted ?? 0 }
  var isIdle: Bool { live?.isIdle ?? true }
}

extension UploadedFrame {
  /// crop mode's frames show the image uncropped, which is not the photo
  func count(in live: LiveHistogram) {
    if crop == nil { live.frame(texture, edit: edit, whole: region.isWhole) }
  }
}

/// Adjust's top: the photo's histogram, with a triangle in each upper
/// corner for the end that clips there, over a line of how it was taken.
/// it stays put over the search field while the settings scroll
struct HistogramPanel: View {
  let model: EditorModel

  /// the graph, triangles included
  private static let graph = 88.0
  /// from the panel's edges to the triangles' slots, within its corners
  private static let inset = 4.0
  private static let line = 16.0
  private static let gap = 8.0

  /// what it takes of the pane, the space under it included. fixed, so
  /// that the field and the settings are in place before it is made
  static func height(_ model: EditorModel) -> CGFloat {
    guard model.imageOpen else { return 0 }
    return top + graph + gap + (model.exposure.items.isEmpty ? 0 : line + gap)
  }
  /// from the pane's top, as the search field
  private static let top = 8.0

  var body: some View {
    let items = model.exposure.items
    VStack(spacing: Self.gap) {
      ZStack(alignment: .top) {
        HistogramGraph(histogram: model.histogram)
          // the shape ends under the triangles
          .padding(.top, ModuleHeader.slotWidth + Self.inset)
          .accessibilityElement()
          .accessibilityAddTraits(.isImage)
          .accessibilityLabel("Histogram")
        HStack {
          ClippingButton(histogram: model.histogram, end: .shadows)
          Spacer()
          ClippingButton(histogram: model.histogram, end: .highlights)
        }
        .padding(.horizontal, Self.inset - PanelStyle.padding)
        .padding(.top, Self.inset)
      }
      .frame(height: Self.graph)
      if !items.isEmpty {
        HStack(spacing: 0) {
          ForEach(Array(items.enumerated()), id: \.element.name) { index, item in
            if index > 0 { Spacer(minLength: 4) }
            Text(item.text)
              .accessibilityLabel("\(item.name), \(item.text)")
          }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.readableSecondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(height: Self.line)
      }
    }
    .padding(.bottom, Self.gap)
    .background { PanelBackground(position: .init(index: 0, of: 1)) }
    .padding(.horizontal, 16)
    .padding(.top, Self.top)
  }
}

/// lit while the photo clips at its end, in the color of its marks, and
/// on, with a fill, while the marks are shown. J is both ends'
private struct ClippingButton: View {
  let histogram: HistogramModel
  let end: ClippingEnds
  @AppStorage private var on: Bool

  init(histogram: HistogramModel, end: ClippingEnds) {
    self.histogram = histogram
    self.end = end
    _on = AppStorage(wrappedValue: false, end == .shadows ? ZoomCommands.shadowClippingKey
                                                          : ZoomCommands.highlightClippingKey)
  }

  var body: some View {
    let clips = histogram.clipping.contains(end)
    let name = end == .shadows ? "Shadow Clipping" : "Highlight Clipping"
    Toggle(isOn: $on) {
      Image(systemName: clips ? "triangle.fill" : "triangle")
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(clips ? AnyShapeStyle(end == .shadows ? Color.blue : Color.red)
                               : AnyShapeStyle(.readableTertiary))
    }
    .toggleStyle(CornerToggleStyle())
    .help(on ? "Hide \(name)" : "Show \(name)")
    .accessibilityLabel("Show \(name)")
    .accessibilityHint(clips ? "The photo clips here." : "Nothing clips here.")
  }
}

/// an icon in a slot, as the headers' buttons, that keeps its fill while on
private struct CornerToggleStyle: ToggleStyle {
  @Environment(\.colorScheme) private var colorScheme

  func makeBody(configuration: Configuration) -> some View {
    Button { configuration.isOn.toggle() } label: { configuration.label }
      .buttonStyle(SlotButtonStyle())
      .background {
        if configuration.isOn {
          RoundedRectangle(cornerRadius: ButtonHighlight.cornerRadius)
            .fill((colorScheme == .dark ? Color.white : .black).opacity(ButtonHighlight.fillAlpha(.pressed)))
        }
      }
      .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
  }
}

private struct HistogramGraph: NSViewRepresentable {
  let histogram: HistogramModel

  func makeNSView(context: Context) -> HistogramView {
    let view = HistogramView()
    view.histogram = histogram
    histogram.view = view
    return view
  }

  func updateNSView(_ view: HistogramView, context: Context) {}
}

/// the shape in layers of its own. its paths come made, from a worker: the
/// main thread only hands them on, and the window server draws them
final class HistogramView: NSView {
  fileprivate var histogram: HistogramModel?
  private let fills = HistogramPart.allCases.map { _ in CAShapeLayer() }
  private let outline = CAShapeLayer()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.lineJoin = .round
    for l in fills + [outline] {
      l.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "contentsScale": NSNull()]
      layer?.addSublayer(l)
    }
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func show(_ drawing: HistogramDrawing) {
    for (layer, path) in zip(fills, drawing.fills) where path != nil || layer.path != nil { layer.path = path }
    outline.path = drawing.outline
  }

  override func layout() {
    super.layout()
    if bounds.width > 0, bounds.height > 0 { histogram?.size = bounds.size }
  }

  override var wantsUpdateLayer: Bool { true }

  // the colors follow the appearance, and Increase Contrast
  override func updateLayer() {
    let dark = [.darkAqua, .vibrantDark].contains(
      effectiveAppearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark]))
    for (layer, part) in zip(fills, HistogramPart.allCases) {
      let c = part.color(dark: dark)
      layer.fillColor = CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
    }
    effectiveAppearance.performAsCurrentDrawingAppearance {
      outline.strokeColor = NSColor.readableTertiaryLabel.cgColor
    }
    let scale = window?.backingScaleFactor ?? 2
    for l in fills + [outline] { l.contentsScale = scale }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsDisplay = true
  }
}

/// room for the histogram over what is under it in Adjust. an offset: laid
/// out again, the module list under Adjust would size more rows with each
/// change of mode
struct UnderHistogram: ViewModifier {
  let model: EditorModel

  func body(content: Content) -> some View {
    let shown = model.pane == .adjust
    content
      .offset(y: shown ? HistogramPanel.height(model) : 0)
      .animation(nil, value: shown)
  }
}

/// the search's results: less tall in Adjust, not moved past the bottom
struct BelowHistogram: ViewModifier {
  let model: EditorModel

  func body(content: Content) -> some View {
    content.padding(.top, model.pane == .adjust ? HistogramPanel.height(model) : 0)
  }
}

/// the histogram's place, and what of it is made
struct WithHistogram: ViewModifier {
  let model: EditorModel
  let fill: InspectorFill

  func body(content: Content) -> some View {
    content.overlay(alignment: .top) {
      if fill.histogram, model.imageOpen {
        HistogramPanel(model: model).modifier(Aside(shown: model.pane == .adjust))
      }
    }
  }
}

/// counts only while Adjust is on screen
struct CountsHistogram: ViewModifier {
  let model: EditorModel

  func body(content: Content) -> some View {
    content.onChange(of: shown, initial: true) { model.showHistogram(shown) }
  }

  private var shown: Bool { model.inspectorPresented && model.pane == .adjust }
}
