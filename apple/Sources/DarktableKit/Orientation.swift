import CoreGraphics

/// how the orientation module (flip.c) turns and mirrors the image:
/// darktable's dt_image_orientation_t (common/image.h:139-155), three bits
/// applied to a point in that order: mirror left to right, mirror top to
/// bottom, then swap x and y (flip.c:292-328, distort_transform). the
/// eight values are every way of turning and mirroring a rectangle
public struct Orientation: Hashable, Sendable, CustomStringConvertible {
  public let rawValue: Int32

  public init(rawValue: Int32) { self.rawValue = rawValue & 7 }

  static let flipY: Int32 = 1
  static let flipX: Int32 = 2
  static let swapXY: Int32 = 4

  public static let none = Orientation(rawValue: 0)
  /// ORIENTATION_ROTATE_CW_90_DEG
  public static let clockwise = Orientation(rawValue: flipY | swapXY)
  /// ORIENTATION_ROTATE_CCW_90_DEG
  public static let counterclockwise = Orientation(rawValue: flipX | swapXY)
  public static let halfTurn = Orientation(rawValue: flipY | flipX)
  public static let mirrored = Orientation(rawValue: flipX)
  public static let upsideDownMirrored = Orientation(rawValue: flipY)
  public static let all = (0..<8).map { Orientation(rawValue: Int32($0)) }

  /// ORIENTATION_NULL: the module's default, the orientation the camera
  /// recorded
  public static let autodetect: Int32 = -1

  public var description: String { "Orientation(\(rawValue))" }

  /// width and height trade places
  public var swapsAxes: Bool { rawValue & Self.swapXY != 0 }

  /// what the image shows: the module's stored value, autodetect being the
  /// camera's orientation (flip.c:491-494, commit_params). switched off, it
  /// turns nothing
  public static func effective(stored: Double, enabled: Bool, image: Orientation) -> Orientation {
    guard enabled else { return .none }
    // NaN, an infinity or a value past an int reads as the default,
    // autodetect (flip.c:520)
    let value = stored.integer(as: Int32.self) ?? autodetect
    return value == autodetect ? image : Orientation(rawValue: value)
  }

  /// one press of the module's buttons, or of the Image menu's items
  public enum Turn: CaseIterable, Sendable {
    case rotateLeft, rotateRight, flipHorizontal, flipVertical

    /// the menu item, and the step of undo
    public var title: String {
      switch self {
      case .rotateLeft: "Rotate Left"
      case .rotateRight: "Rotate Right"
      case .flipHorizontal: "Flip Horizontal"
      case .flipVertical: "Flip Vertical"
      }
    }

    /// the same turn given to an upright image
    public var orientation: Orientation { Orientation.none.applying(self) }
  }

  /// the orientation after a turn of what is shown: flip.c's buttons,
  /// do_rotate (598-623), _flip_h (635-648) and _flip_v (650-664). a mirror
  /// of a swapped image swaps the other bit, as the axes are traded
  public func applying(_ turn: Turn) -> Orientation {
    var o = rawValue
    let swapped = o & Self.swapXY != 0
    switch turn {
    case .rotateLeft:
      o ^= swapped ? Self.flipY : Self.flipX
      o ^= Self.swapXY
    case .rotateRight:
      o ^= swapped ? Self.flipX : Self.flipY
      o ^= Self.swapXY
    case .flipHorizontal:
      o ^= swapped ? Self.flipY : Self.flipX
    case .flipVertical:
      o ^= swapped ? Self.flipX : Self.flipY
    }
    return Orientation(rawValue: o)
  }

  /// where a point of the upright image lands, in fractions of the width
  /// and height (flip.c distort_transform)
  public func map(_ p: CGPoint) -> CGPoint {
    var x = p.x, y = p.y
    if rawValue & Self.flipX != 0 { x = 1 - x }
    if rawValue & Self.flipY != 0 { y = 1 - y }
    return swapsAxes ? CGPoint(x: y, y: x) : CGPoint(x: x, y: y)
  }

  /// the upright point that lands at `p` (flip.c distort_backtransform)
  public func unmap(_ p: CGPoint) -> CGPoint {
    var x = p.x, y = p.y
    if swapsAxes { swap(&x, &y) }
    if rawValue & Self.flipX != 0 { x = 1 - x }
    if rawValue & Self.flipY != 0 { y = 1 - y }
    return CGPoint(x: x, y: y)
  }

  /// a rectangle in fractions of the image, as it lands
  public func map(_ r: CGRect) -> CGRect {
    let a = map(CGPoint(x: r.minX, y: r.minY)), b = map(CGPoint(x: r.maxX, y: r.maxY))
    return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
  }

  /// the turn from an image shown at `from` to this: its map takes a
  /// point of the image as shown at `from` to where it is shown at this
  public func relative(to from: Orientation) -> Orientation {
    let probes = [CGPoint(x: 0.25, y: 0.125), CGPoint(x: 0.5, y: 0.75)]
    return Self.all.first { r in
      probes.allSatisfy { r.map(from.map($0)) == map($0) }
    }!
  }

  /// crop's rectangle, as left, top, right and bottom edges in fractions,
  /// after a turn: what crop.c's _crop_handle_flip (1301-1316) does when
  /// the orientation module turns the image under it
  public static func cropEdges(_ e: (left: Double, top: Double, right: Double, bottom: Double), after turn: Turn)
    -> (left: Double, top: Double, right: Double, bottom: Double) {
    switch turn {
    case .flipHorizontal: (1 - e.right, e.top, 1 - e.left, e.bottom)
    case .flipVertical: (e.left, 1 - e.bottom, e.right, 1 - e.top)
    case .rotateRight: (1 - e.bottom, e.left, 1 - e.top, e.right)
    case .rotateLeft: (e.top, 1 - e.right, e.bottom, 1 - e.left)
    }
  }
}
