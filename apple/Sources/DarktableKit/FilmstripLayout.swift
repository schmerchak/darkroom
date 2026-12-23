import CoreGraphics
import Foundation

/// where the filmstrip's photos lie in a panel of some height: square cells
/// side by side, each the photo, fitted into a square, over its marks
public struct FilmstripLayout: Equatable, Sendable {
  public static let heights = 60.0...200.0
  public static let standard = 96.0
  /// its height in the user's defaults
  public static let heightKey = "filmstripHeight"

  public let height: Double
  /// around a cell, and inside it around the photo
  public static let margin = 4.0
  public static let marks = 12.0

  public init(height: Double) { self.height = min(max(height, Self.heights.lowerBound), Self.heights.upperBound) }

  /// the photo's square
  public var side: Double { height - 4 * Self.margin - Self.marks }
  public var cell: CGSize { CGSize(width: side + 2 * Self.margin, height: height - 2 * Self.margin) }
  private var pitch: Double { cell.width + Self.margin }

  public func width(of count: Int) -> Double { Double(count) * pitch + Self.margin }
  public func frame(of place: Int) -> CGRect {
    CGRect(origin: CGPoint(x: Self.margin + Double(place) * pitch, y: Self.margin), size: cell)
  }

  /// the places that show anything between two points along the strip
  public func places(from: Double, to: Double, of count: Int) -> Range<Int> {
    guard count > 0, to > from else { return 0..<0 }
    let first = min(max(Int((from / pitch).rounded(.down)), 0), count)
    return first..<max(min(Int((to / pitch).rounded(.up)), count), first)
  }

  /// those to have ready: as many again on each side, nearest first
  public func near(_ shown: Range<Int>, of count: Int) -> [Int] {
    (0..<shown.count).flatMap { [shown.upperBound + $0, shown.lowerBound - 1 - $0] }.filter { (0..<count).contains($0) }
  }

  /// where to scroll to for a place and its neighbors to be in sight:
  /// nowhere if they are, just far enough if they are close, and else with
  /// it in the middle
  public func offset(showing place: Int, from offset: Double, width: Double, of count: Int) -> Double {
    let frame = frame(of: place), most = max(self.width(of: count) - width, 0)
    // in a strip too narrow for three, the photo itself
    let room = min(pitch, max((width - frame.width) / 2, 0))
    let left = frame.minX - room, right = frame.maxX + room - width
    let to = offset > left ? left : offset < right ? right : offset
    let isFar = abs(to - offset) > width / 2 || frame.width > width
    return min(max(isFar ? frame.midX - width / 2 : to, 0), most)
  }

  /// the panel's edge dragged up by so much, from a height: it stops at the
  /// smallest, and well past that the panel closes
  public static func dragged(from height: Double, up: Double) -> (height: Double, isShown: Bool) {
    let to = height + up
    return (FilmstripLayout(height: to).height, to >= heights.lowerBound / 2)
  }
}
