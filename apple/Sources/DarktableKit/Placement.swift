import Foundation

/// where overlay and watermark put their image or text: one of nine
/// points, stored as an int from 0, top left, row by row to 8, bottom
/// right (overlay.c:568-579 and watermark.c:1013-1025 place it so;
/// gui_init lays its toggle buttons out the same way, overlay.c:1649-1653,
/// watermark.c:1544-1548)
public struct Placement: Sendable, Hashable, CaseIterable {
  public enum Row: Int, Sendable, CaseIterable { case top, middle, bottom }
  public enum Column: Int, Sendable, CaseIterable { case left, center, right }

  public let row: Row
  public let column: Column

  public init(row: Row, column: Column) {
    self.row = row
    self.column = column
  }

  /// the stored value's point; nil for a value outside 0-8, which
  /// darktable places nowhere either
  public init?(stored: Double) {
    guard stored == stored.rounded(), (0...8).contains(stored) else { return nil }
    let i = Int(stored)
    self.init(row: Row(rawValue: i / 3)!, column: Column(rawValue: i % 3)!)
  }

  public var stored: Double { Double(row.rawValue * 3 + column.rawValue) }

  public static let allCases: [Placement] = Row.allCases.flatMap { row in
    Column.allCases.map { Placement(row: row, column: $0) }
  }

  /// the modules with this setting, and its name
  public static let fields: Set<String> = ["overlay.alignment", "watermark.alignment"]

  /// what VoiceOver and the help tag call it: "Top left", "Center"
  public var name: String {
    switch (row, column) {
    case (.middle, .center): "Center"
    case (.middle, let c): c == .left ? "Left" : "Right"
    case (let r, .center): r == .top ? "Top" : "Bottom"
    case (let r, let c): "\(r == .top ? "Top" : "Bottom") \(c == .left ? "left" : "right")"
    }
  }

  /// an SF Symbol pointing where it goes; the center a dot
  public var symbol: String {
    switch (row, column) {
    case (.top, .left): "arrow.up.left"
    case (.top, .center): "arrow.up"
    case (.top, .right): "arrow.up.right"
    case (.middle, .left): "arrow.left"
    case (.middle, .center): "circle.fill"
    case (.middle, .right): "arrow.right"
    case (.bottom, .left): "arrow.down.left"
    case (.bottom, .center): "arrow.down"
    case (.bottom, .right): "arrow.down.right"
    }
  }
}
