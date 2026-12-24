import CoreGraphics
import Foundation

/// where the filmstrip's photos lie in a panel of some height: square cells
/// side by side, each the photo, fitted into a square, with its marks on it
public struct FilmstripLayout: Equatable, Sendable {
  public static let heights = 60.0...200.0
  public static let standard = 96.0
  /// its height in the user's defaults
  public static let heightKey = "filmstripHeight"

  public let height: Double
  /// around a cell, and inside it around the photo
  public static let margin = 4.0

  public init(height: Double) { self.height = height.held(to: Self.heights) }

  /// the photo's square
  public var side: Double { height - 4 * Self.margin }
  public var cell: CGSize { CGSize(width: side + 2 * Self.margin, height: height - 2 * Self.margin) }
  private var pitch: Double { cell.width + Self.margin }

  public func width(of count: Int) -> Double { Double(count) * pitch + Self.margin }
  public func frame(of place: Int) -> CGRect {
    CGRect(origin: CGPoint(x: Self.margin + Double(place) * pitch, y: Self.margin), size: cell)
  }

  /// the photo as it is drawn in its square. nil, there is no picture yet:
  /// all of it
  public static func photo(_ size: CGSize?, in square: CGRect) -> CGRect {
    guard let size, size.width > 0, size.height > 0 else { return square }
    let scale = min(square.width / size.width, square.height / size.height)
    return square.insetBy(dx: (square.width - size.width * scale) / 2, dy: (square.height - size.height * scale) / 2)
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

/// where a photo's marks lie on it: its label top left, its flag top right,
/// its stars in the middle at the bottom
public struct FilmstripMarks: Equatable, Sendable {
  /// a symbol's height, and its width
  public let size: Double
  /// from one star to the next
  public static func pitch(_ size: Double) -> Double { size + (size / 8).rounded() }
  /// one star and how many there are
  static func compact(_ size: Double) -> Double { pitch(size) + (size * 0.75).rounded(.up) }

  public private(set) var label: CGRect?
  public private(set) var flag: CGRect?
  public private(set) var stars: CGRect?
  /// the stars are one and a count
  public private(set) var isCompact = false

  /// they grow with the photo's square, less than it does. in few steps: the
  /// strip draws them once for each size. in the standard strip it is the
  /// largest that leaves room for five stars across a 2:3 photo
  static func size(side: Double) -> Double {
    switch side {
    case ..<80: 8
    case ..<112: 9
    case ..<160: 12
    default: 14
    }
  }

  /// `side`: of the square the photo is fitted into
  public init(_ marks: PhotoMarks, on photo: CGRect, side: Double) {
    let size = Self.size(side: side)
    self.size = size
    // from the photo's edge, and at the least between two marks
    let inset = (size / 2).rounded(.down), gap = (size / 4).rounded()
    let hasLabel = marks.label != nil, hasFlag = marks.flag != .none
    // too flat for the stars to lie below the corners: in line, between them
    let isInLine = photo.height < 2 * (size + inset) + gap && marks.stars > 0 && (hasLabel || hasFlag)
    /// how wide a photo has to be for its marks, the stars taking up so much
    func needed(_ stars: Double) -> Double {
      let corners = (hasLabel ? size : 0) + (hasFlag ? size : 0) + (hasLabel && hasFlag ? gap : 0)
      // a row of stars may come closer to the edge than what is in a corner
      return max(corners + 2 * inset, isInLine ? stars + 2 * (size + gap + inset) : stars + 2 * gap)
    }
    var width = marks.stars == 0 ? 0 : Double(marks.stars - 1) * Self.pitch(size) + size
    if marks.stars > 1, needed(width) > photo.width {
      isCompact = true
      width = Self.compact(size)
    }
    // on a photo too narrow or too flat even so they reach past its edges,
    // as far on one side as on the other, and not over each other
    let area = photo.insetBy(dx: min(photo.width - needed(width), 0) / 2, dy: min(photo.height - size - 2 * inset, 0) / 2)
    let top = isInLine ? area.midY - size / 2 : area.minY + inset
    let bottom = isInLine ? top : area.maxY - inset - size
    func mark(_ x: Double, _ y: Double, _ width: Double) -> CGRect {
      CGRect(x: x.rounded(), y: y.rounded(), width: width, height: size)
    }
    if hasLabel { label = mark(area.minX + inset, top, size) }
    if hasFlag { flag = mark(area.maxX - inset - size, top, size) }
    if marks.stars > 0 { stars = mark(area.midX - width / 2, bottom, width) }
  }
}
