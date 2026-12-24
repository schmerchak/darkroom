import DarktableKit
import SwiftUI

private extension EditorModel {
  /// a skeleton stands in the pane's place
  func covers(_ mode: InspectorMode, _ fill: InspectorFill) -> Bool {
    // the search has its results from the photo, not from the rows
    if mode == .modules, inspector.searching, !modules.isEmpty { return false }
    return hold.shows(filled: fill.ready.contains(mode)) == .skeleton
  }
}

extension View {
  /// whether VoiceOver reads out what is in a pane. hidden alone, what is in
  /// a scroll view still is, and all of it where a view around the pane says
  /// that it is not hidden
  func readOut(_ shown: Bool) -> some View {
    accessibilityElement(children: shown ? .contain : .ignore).accessibilityHidden(!shown)
  }
}

/// a pane while it fills: laid out and out of sight, then all of it at once
struct ShownWhole: ViewModifier {
  let model: EditorModel
  let fill: InspectorFill
  let mode: InspectorMode
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    let covered = model.covers(mode, fill)
    // of the opacity alone: a photo's rows may come along with it
    content.animation(PaneSkeleton.fade(covered, reduceMotion)) { $0.opacity(covered ? 0 : 1) }
      .readOut(!covered)
  }
}

/// what stands in for the shown pane until it is whole: its panels and where
/// their settings go, in the system's gray. it takes the clicks meant for the
/// pane under it, and those for the last photo's panel while the next opens,
/// whose settings are nobody's
struct PaneSkeleton: View {
  let model: EditorModel
  let fill: InspectorFill
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static func fade(_ covered: Bool, _ reduceMotion: Bool) -> Animation? {
    covered || reduceMotion ? nil : .easeOut(duration: 0.2)
  }

  var body: some View {
    let mode = model.pane, covered = model.covers(mode, fill)
    ZStack(alignment: .top) {
      if model.hold.isWaiting { Color.clear.contentShape(.rect) }
      if covered {
        SkeletonPane(mode: mode, model: model)
          .contentShape(.rect)
          .transition(.opacity)
      }
    }
    .animation(Self.fade(covered, reduceMotion), value: covered)
    .onChange(of: covered, initial: true) { model.skeletonShown = covered }
    // the search field is the pane's own
    .padding(.top, mode == .modules ? SkeletonPane.fieldHeight : 0)
    // a mode's skeleton does not fade over the next mode
    .id(mode)
  }
}

/// each pane as a photo usually fills it, with what the user has open. from
/// the preferences alone: it does not change when the photo opens
private struct SkeletonPane: View {
  let mode: InspectorMode
  let model: EditorModel
  /// the search field, and the room around it
  static let fieldHeight = 40.0

  var body: some View {
    Group {
      switch mode {
      case .modules: modules
      case .adjust: adjust.padding(.vertical, PanelStyle.gap)
      case .info: info.padding(.vertical, PanelStyle.gap)
      case .crop: crop.padding(.vertical, PanelStyle.gap)
      }
    }
    .padding(.horizontal, PanelStyle.margin)
    // as tall as in a scroll view, cut off at the pane's end
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .clipped()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Loading")
    .accessibilityAddTraits(.isStaticText)
  }

  private func rows(_ kind: SkeletonRow.Kind, _ names: [Double]) -> some View {
    ForEach(names.indices, id: \.self) { SkeletonRow(kind, names[$0]) }
  }

  private var adjust: some View {
    VStack(alignment: .leading, spacing: PanelStyle.gap) {
      PanelBackground(position: .init(index: 0, of: 1)).frame(height: HistogramPanel.panel)
      ForEach(Adjust.Group.allCases, id: \.self) { group in
        TitledPanel(isExpanded: group != .film && model.inspector.adjustOpen(group)) {
          SkeletonTitle(width: 72)
        } content: {
          switch group {
          case .whiteBalance:
            SkeletonRow(.menu, 48)
            SkeletonRow(.captioned, 80)
            SkeletonRow(.captioned, 32)
          case .light: rows(.slider, [64, 72, 56, 64, 56, 40])
          default: rows(.slider, [56, 64])
          }
        }
      }
    }
  }

  private var modules: some View {
    let state = model.inspector
    return VStack(alignment: .leading, spacing: 0) {
      if !state.favorites.isEmpty {
        SkeletonSection()
        if state.sectionOpen(.favorites) {
          ForEach(Array(state.favorites.enumerated()), id: \.element) { i, op in
            SkeletonHeader(width: Self.names[i % Self.names.count])
            if state.expanded.contains("\(op)#0") {
              StackedSettingsPanel {
                SkeletonRow(.menu, 40)
                SkeletonRow(.slider, 96)
                SkeletonRow(.slider, 56)
                SkeletonRow(.value, 120)
              }
              .padding(.bottom, 4)
            }
          }
        }
      }
      SkeletonSection().padding(.top, state.favorites.isEmpty ? 0 : 3)
      if state.sectionOpen(.rest) {
        ForEach(0..<40, id: \.self) { SkeletonHeader(width: Self.names[$0 * 3 % Self.names.count]) }
      }
    }
  }
  /// of module names, in points
  private static let names = [64.0, 88, 112, 56, 96, 72, 128, 80]

  private var info: some View {
    VStack(alignment: .leading, spacing: PanelStyle.gap) {
      StackedSettingsPanel {
        VStack(alignment: .leading, spacing: 0) { ForEach([104, 144, 120], id: \.self) { SkeletonText(width: $0).frame(height: 18) } }
        rows(.value, [72, 80, 56, 24])
      }
      StackedSettingsPanel { rows(.field, [24, 48, 64, 40]) }
      StackedSettingsPanel { rows(.value, [56, 48]) }
      StackedSettingsPanel { SkeletonRow(.field, 32) }
      SkeletonTitle(width: 32)
    }
  }

  private var crop: some View {
    TitledPanel { SkeletonTitle(width: 32) } content: {
      SkeletonRow(.menu, 40)
      SkeletonRow(.slider, 32)
      SkeletonRow(.value, 72)
    }
  }
}

/// a line of text yet to come
private struct SkeletonText: View {
  let width: Double
  var body: some View { SkeletonShape().frame(width: width, height: 8) }
}

private struct SkeletonShape: View {
  var body: some View { RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .tertiarySystemFill)) }
}

/// a group's title over its panel (DisclosureTitle)
private struct SkeletonTitle: View {
  let width: Double
  var body: some View { SkeletonText(width: width).frame(height: ModuleHeader.slotWidth) }
}

/// a group's title in the module list
private struct SkeletonSection: View {
  var body: some View {
    SkeletonText(width: 56).padding(.bottom, 6).frame(height: 29, alignment: .bottom)
  }
}

/// a module's header: its switch and its name
private struct SkeletonHeader: View {
  let width: Double
  var body: some View {
    HStack(spacing: ModuleHeader.nameSpacing) {
      SkeletonShape().frame(width: ModuleHeader.switchWidth, height: ModuleHeader.switchWidth)
      SkeletonText(width: width)
    }
    .frame(height: 32)
  }
}

/// a setting's name and its value or control, as tall as the setting
private struct SkeletonRow: View {
  enum Kind { case menu, slider, captioned, value, field }
  let kind: Kind
  let name: Double

  init(_ kind: Kind, _ name: Double) { (self.kind, self.name) = (kind, name) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        SkeletonText(width: name)
        Spacer(minLength: 0)
        switch kind {
        case .menu: SkeletonShape().frame(width: 96, height: 20)
        case .field: EmptyView()
        default: SkeletonText(width: 40)
        }
      }
      .frame(height: kind == .menu || kind == .value ? 20 : 16)
      switch kind {
      case .slider: track
      case .captioned:
        track
        HStack {
          SkeletonText(width: 24)
          Spacer(minLength: 0)
          SkeletonText(width: 32)
        }
        .frame(height: 13)
      case .field: SkeletonShape().frame(height: 22).padding(.top, 2)
      default: EmptyView()
      }
    }
  }

  private var track: some View { SkeletonShape().frame(height: 4).frame(height: 14) }
}
