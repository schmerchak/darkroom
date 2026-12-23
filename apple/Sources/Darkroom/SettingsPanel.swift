import DarktableKit
import SwiftUI

/// a group's settings as one panel (PanelStyle): each view in `content` is
/// a row, with a separator between it and the next. in a List each stays a
/// row of the list, which makes only those on screen, and draws its own
/// part of the panel
struct SettingsPanel<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    Group(subviews: content) { rows in
      ForEach(Array(rows.enumerated()), id: \.element.panelRowID) { index, row in
        row.modifier(PanelRow(position: .init(index: index, of: rows.count), listed: true))
          .listRowInsets(.vertical, 0)
      }
    }
  }
}

/// the same in a stack: there the panel is one shape behind its rows, and
/// comes, goes and grows as one
struct StackedSettingsPanel<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Group(subviews: content) { rows in
        ForEach(Array(rows.enumerated()), id: \.element.panelRowID) { index, row in
          row.modifier(PanelRow(position: .init(index: index, of: rows.count), listed: false))
        }
      }
    }
    .background { PanelBackground(position: .init(index: 0, of: 1)) }
  }
}

/// a group's title over its panel, in a stack
struct TitledPanel<Title: View, Content: View>: View {
  var isExpanded = true
  @ViewBuilder let title: Title
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: PanelStyle.titleGap) {
      title
      if isExpanded { StackedSettingsPanel { content } }
    }
  }
}

extension ContainerValues {
  /// a setting's id, for scrolling to it: its row in the panel has this id
  @Entry var settingID: String? = nil
}

private extension Subview {
  var panelRowID: AnyHashable { containerValues.settingID.map { AnyHashable($0) } ?? AnyHashable(id) }
}

/// one setting in a panel, at the pane's margins
private struct PanelRow: ViewModifier {
  let position: PanelStyle.Position
  /// in a list: draws its part of the panel
  let listed: Bool

  func body(content: Content) -> some View {
    content
      .settingRowSize()
      // the numbers without a bezel, and names and reasons wrapping:
      // a sidebar's list keeps its rows' text to one line
      .textFieldStyle(.plain)
      .lineLimit(nil)
      .frame(maxWidth: .infinity, minHeight: PanelStyle.minContentHeight, alignment: .leading)
      .padding(.vertical, PanelStyle.rowPadding)
      .overlay(alignment: .top) { if !position.first { PanelSeparator() } }
      .background { if listed { PanelBackground(position: position) } }
  }
}

private struct PanelSeparator: View {
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    // decoration, not needed to tell the settings apart: with Increase
    // Contrast at 3:1, and so is the panel's edge
    Rectangle()
      .fill(contrast == .increased ? .readableTertiary : Color(nsColor: .separatorColor))
      .frame(height: PanelStyle.separatorWidth)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

/// a row's part of the panel, or the whole of it, reaching past the row's
/// content to the panel's edges
private struct PanelBackground: View {
  let position: PanelStyle.Position
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let radii = RectangleCornerRadii(topLeading: position.topRadius, bottomLeading: position.bottomRadius,
                                     bottomTrailing: position.bottomRadius, topTrailing: position.topRadius)
    UnevenRoundedRectangle(cornerRadii: radii)
      .fill(Color(nsColor: PanelStyle.fill(dark: colorScheme == .dark)))
      .overlay { if contrast == .increased { PanelEdge(position: position).stroke(.readableTertiary) } }
      .padding(.horizontal, -PanelStyle.padding)
  }
}

/// the panel's outline where a row has it: its sides, and the top and
/// bottom of the first and last
private struct PanelEdge: Shape {
  let position: PanelStyle.Position

  func path(in rect: CGRect) -> Path {
    let r = rect.insetBy(dx: 0.5, dy: 0)
    let top = position.first ? r.minY + 0.5 : r.minY, bottom = position.last ? r.maxY - 0.5 : r.maxY
    let (t, b) = (position.topRadius, position.bottomRadius)
    return Path { p in
      p.move(to: CGPoint(x: r.midX, y: top))
      if position.first {
        p.addArc(tangent1End: CGPoint(x: r.minX, y: top), tangent2End: CGPoint(x: r.minX, y: bottom), radius: t)
      } else {
        p.move(to: CGPoint(x: r.minX, y: top))
      }
      if position.last {
        p.addArc(tangent1End: CGPoint(x: r.minX, y: bottom), tangent2End: CGPoint(x: r.maxX, y: bottom), radius: b)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: bottom), tangent2End: CGPoint(x: r.maxX, y: top), radius: b)
      } else {
        p.addLine(to: CGPoint(x: r.minX, y: bottom))
        p.move(to: CGPoint(x: r.maxX, y: bottom))
      }
      if position.first {
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: top), tangent2End: CGPoint(x: r.midX, y: top), radius: t)
        p.addLine(to: CGPoint(x: r.midX, y: top))
      } else {
        p.addLine(to: CGPoint(x: r.maxX, y: top))
      }
    }
  }
}
