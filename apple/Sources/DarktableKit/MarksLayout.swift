import CoreGraphics

/// where a photo's marks lie on it: its label top left, its flag top right,
/// its stars in the middle at the bottom. in the filmstrip and in the grid
public struct MarksLayout: Equatable, Sendable {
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

  /// the photo as it is drawn, whole, in a rectangle. nil, there is no picture yet:
  /// all of it
  public static func photo(_ size: CGSize?, in room: CGRect) -> CGRect {
    guard let size, size.width > 0, size.height > 0 else { return room }
    let scale = min(room.width / size.width, room.height / size.height)
    return room.insetBy(dx: (room.width - size.width * scale) / 2, dy: (room.height - size.height * scale) / 2)
  }

  /// they grow with the strip's squares and the grid's rows, less than those
  /// do. in few steps: they are drawn once for each size. in the standard strip
  /// it is the largest that leaves room for five stars across a 2:3 photo
  static func size(side: Double) -> Double {
    switch side {
    case ..<80: 8
    case ..<112: 9
    case ..<160: 12
    case ..<240: 14
    default: 16
    }
  }

  /// `side`: of the square the photo is fitted into, or its row's height.
  /// `cell`: what the marks stay inside of. on a sliver of a photo, which only
  /// the grid has as a cell, they are smaller for it
  public init(_ marks: PhotoMarks, on photo: CGRect, side: Double, within cell: CGRect) {
    var size = Self.size(side: side)
    self.init(marks, on: photo, size: size)
    while size > 1, ![label, flag, stars].allSatisfy({ $0.map(cell.contains) ?? true }) {
      size -= 1
      self.init(marks, on: photo, size: size)
    }
  }

  private init(_ marks: PhotoMarks, on photo: CGRect, size: Double) {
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
