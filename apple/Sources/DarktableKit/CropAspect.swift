import CoreGraphics
import Foundation

/// crop's aspect ratio (crop.c). params ratio_d and ratio_n hold it: 0 and
/// 0 for freehand, ±1 and 0 for the original image's ratio, otherwise a
/// ratio d:n with d >= n. a negative d turns the box the other way round
/// from the image: a portrait box on a landscape image (crop.c:366-372,
/// 643-655). the pipe does not hold the box to it: darktable's GUI fits
/// the box to the ratio as it is chosen (_aspect_apply, crop.c:779-880),
/// and so does this
public enum CropAspect {
  public static let op = "crop"
  public static let boxFields = ["cx", "cy", "cw", "ch"]

  /// one of darktable's ratios
  public struct Preset: Sendable, Hashable, Identifiable {
    public let name: String
    public let d: Int
    public let n: Int
    public var id: String { "\(d):\(n)" }
  }

  /// darktable's list (crop.c:1335-1358), in its order: freehand and the
  /// original ratio, then from most square to least (_aspect_ratio_cmp)
  public static let presets: [Preset] = [
    Preset(name: "Freehand", d: 0, n: 0),
    Preset(name: "Original image", d: 1, n: 0),
    Preset(name: "Square", d: 1, n: 1),
    Preset(name: "10:8 in print", d: 2445, n: 2032),
    Preset(name: "5:4, 4x5, 8x10", d: 5, n: 4),
    Preset(name: "11x14", d: 14, n: 11),
    Preset(name: "45x35, portrait", d: 45, n: 35),
    Preset(name: "8.5x11, letter", d: 110, n: 85),
    Preset(name: "4:3, VGA, TV", d: 4, n: 3),
    Preset(name: "5x7", d: 7, n: 5),
    Preset(name: "ISO 216, DIN 476, A4", d: 14142136, n: 10000000),
    Preset(name: "3:2, 4x6, 35mm", d: 3, n: 2),
    Preset(name: "16:10, 8x5", d: 16, n: 10),
    Preset(name: "Golden cut", d: 16180340, n: 10000000),
    Preset(name: "16:9, HDTV", d: 16, n: 9),
    Preset(name: "Widescreen", d: 185, n: 100),
    Preset(name: "1.91:1", d: 1080, n: 566),
    Preset(name: "2:1, Univisium", d: 2, n: 1),
    Preset(name: "CinemaScope", d: 235, n: 100),
    Preset(name: "21:9", d: 237, n: 100),
    Preset(name: "Anamorphic", d: 239, n: 100),
    Preset(name: "65:24, XPan", d: 65, n: 24),
    Preset(name: "3:1, panorama", d: 300, n: 100),
  ]

  public static let freehand = presets[0]

  /// the preset the params name, or nil for a ratio not in the list (a
  /// camera's own, crop.c:957). -1 and -1, the default, tells darktable to
  /// take the aspect last chosen from its preferences (crop.c:1203-1207);
  /// none is kept here, so it is freehand, as darktable's is at first
  /// (gui_reset, crop.c:1193-1195)
  public static func preset(d: Double, n: Double) -> Preset? {
    guard let (d, n) = stored(d: d, n: n) else { return freehand }
    if (d == -1 && n == -1) || n == 0 && abs(d) != 1 { return freehand }
    return presets.first { $0.d == abs(d) && $0.n == n }
  }

  /// "3:2" for a ratio not in the list
  public static func customName(d: Double, n: Double) -> String {
    guard let (d, n) = stored(d: d, n: n) else { return "?" }
    return "\(abs(d)):\(n)"
  }

  /// the params' ints (crop.c:66-67). nil for NaN, an infinity or a value
  /// past an int, which no ratio is: freehand, as the default -1 and -1
  private static func stored(d: Double, n: Double) -> (Int, Int)? {
    guard let d = d.integer(as: Int32.self), let n = n.integer(as: Int32.self) else { return nil }
    return (Int(d), Int(n))
  }

  /// a box fixed to a ratio, which can be turned round: not freehand, not
  /// square
  public static func turns(d: Double, n: Double) -> Bool {
    guard let ratio = ratio(d: d, n: n, input: (1, 1)) else { return false }
    return ratio != 1 || n == 0
  }

  /// the box's width over its height in the image, in pixels, or nil for
  /// freehand. `input` is the size of the image crop is given
  public static func ratio(d: Double, n: Double, input: (width: Double, height: Double)) -> Double? {
    guard let (d, n) = stored(d: d, n: n) else { return nil }
    guard input.width > 0, input.height > 0 else { return nil }
    let long: Double
    if n == 0 {
      // the original ratio: crop.c:741-747 takes the image's, long side
      // over short
      guard abs(d) == 1 else { return nil }
      long = max(input.width, input.height) / min(input.width, input.height)
    } else {
      guard d != 0, d != -1 || n != -1 else { return nil }
      long = Double(max(abs(d), n)) / Double(min(abs(d), n))
    }
    // the box's long side lies along the image's, or across it when d is
    // negative (crop.c:791-794, _aspect_ratio_get)
    return portrait(d: Double(d), input: input) ? 1 / long : long
  }

  /// whether a box of this ratio stands upright on the image
  public static func portrait(d: Double, input: (width: Double, height: Double)) -> Bool {
    (input.width >= input.height) != (d > 0)
  }

  /// the box, as fractions of the image crop is given
  public struct Box: Sendable, Equatable {
    public var x, y, w, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) {
      self.x = x; self.y = y; self.w = w; self.h = h
    }
    /// from the params: cx and cy are the top-left corner, cw and ch the
    /// bottom-right one
    public init(_ values: [String: Double]) {
      let cx = values["cx"] ?? 0, cy = values["cy"] ?? 0
      self.init(x: cx, y: cy, w: (values["cw"] ?? 1) - cx, h: (values["ch"] ?? 1) - cy)
    }
    public var params: [String: Double] { ["cx": x, "cy": y, "cw": x + w, "ch": y + h] }
  }

  /// which edge stays where it is along the side that is kept
  public enum Anchor: Sendable { case center, leading, trailing }

  /// `box` at `ratio` (width over height in pixels): its width kept and its
  /// height made to match about its middle, or the other way round, then
  /// made smaller as needed to stay in the image. darktable's
  /// _aspect_apply (crop.c:836-880) does the same but, when the box
  /// overflows, shrinks it from one side; here it shrinks about the anchor
  /// and the free side's middle, so a box chosen from the menu stays centered
  public static func fitted(_ box: Box, ratio: Double, input: (width: Double, height: Double),
                            keepWidth: Bool, anchor: Anchor = .center) -> Box {
    guard ratio > 0, input.width > 0, input.height > 0, box.w > 0, box.h > 0 else { return box }
    let image = input.width / input.height
    var b = box
    // fractions of the image: w * width / (h * height) == ratio
    if keepWidth {
      let h = b.w * image / ratio
      b.y += (b.h - h) / 2
      b.h = h
    } else {
      let w = b.h * ratio / image
      b.x += (b.w - w) / 2
      b.w = w
    }
    // along the kept side, the room the anchor leaves; across it, the image
    let (kept, keptAt) = keepWidth ? (b.w, b.x) : (b.h, b.y)
    let room: Double = switch anchor {
    case .center: 1
    case .leading: 1 - keptAt
    case .trailing: keptAt + kept
    }
    let scale = min(1, room / kept, 1 / (keepWidth ? b.h : b.w))
    func shrink(_ at: Double, _ size: Double, _ anchor: Anchor) -> (Double, Double) {
      let s = size * scale
      let start: Double = switch anchor {
      case .center: at + (size - s) / 2
      case .leading: at
      case .trailing: at + size - s
      }
      return (min(max(start, 0), 1 - s), s)
    }
    (b.x, b.w) = shrink(b.x, b.w, keepWidth ? anchor : .center)
    (b.y, b.h) = shrink(b.y, b.h, keepWidth ? .center : anchor)
    return b
  }

  /// the params that choose `preset`, the box fitted to it. a box turned
  /// round stays so
  public static func choosing(_ preset: Preset, values: [String: Double],
                              input: (width: Double, height: Double)) -> [String: Double] {
    let current = (d: values["ratio_d"] ?? 0, n: values["ratio_n"] ?? 0)
    // -1 and -1 is the default, not a turned box
    let turned = current.d < 0 && !(current.d == -1 && current.n == -1)
    let d = Double(turned ? -preset.d : preset.d)
    var out = ["ratio_d": d, "ratio_n": Double(preset.n)]
    if let ratio = ratio(d: d, n: Double(preset.n), input: input) {
      // as crop.c:1103 does: GRAB_HORIZONTAL
      out.merge(fitted(Box(values), ratio: ratio, input: input, keepWidth: true).params) { $1 }
    }
    return out
  }

  /// the params with the box turned round (crop.c:1250-1260, _event_key_swap)
  public static func turning(values: [String: Double], input: (width: Double, height: Double)) -> [String: Double] {
    let d = -(values["ratio_d"] ?? 0), n = values["ratio_n"] ?? 0
    var out = ["ratio_d": d]
    if let ratio = ratio(d: d, n: n, input: input) {
      // the side along the image's long one is kept
      let keepWidth = (input.width >= input.height) == (d < 0)
      out.merge(fitted(Box(values), ratio: ratio, input: input, keepWidth: keepWidth).params) { $1 }
    }
    return out
  }

  /// `change`, the aspect menu's params or X's, with its box held inside
  /// `picture`: a turned picture's corners (Straighten.picture), in the
  /// pixels of `bounds`, the image crop is given. a box reaching into the
  /// empty corners is made smaller about its middle, at its shape, as
  /// Straighten.turned holds it while the angle changes and a drag is held
  /// (CropBox.constrained). no picture (level, where the bounds hold the
  /// box), a box inside it, or a change that moves no edge: as it is
  public static func held(_ change: [String: Double], values: [String: Double], in picture: [CGPoint]?,
                          bounds: CGRect) -> [String: Double] {
    guard let picture, change["cx"] != nil, bounds.width > 0, bounds.height > 0 else { return change }
    let b = Box(values.merging(change) { $1 })
    let box = CGRect(x: bounds.minX + b.x * bounds.width, y: bounds.minY + b.y * bounds.height,
                     width: b.w * bounds.width, height: b.h * bounds.height)
    let fit: CGRect
    if let f = Straighten.fitted(box.size, at: CGPoint(x: box.midX, y: box.midY), in: picture) {
      guard f.width < box.width * (1 - 1e-12) else { return change }
      fit = f
    } else if let f = Straighten.fitted(box.size, at: Straighten.centroid(picture), in: picture) {
      // a middle outside the picture, which a box can hardly have: the
      // picture's
      fit = f
    } else {
      return change
    }
    let inside = Box(x: (fit.minX - bounds.minX) / bounds.width, y: (fit.minY - bounds.minY) / bounds.height,
                     w: fit.width / bounds.width, h: fit.height / bounds.height)
    return change.merging(inside.params) { $1 }
  }

  /// the params for one edge of the box moved to `value`, the box kept at
  /// its ratio: the edges across it move about their middle, as darktable
  /// does (gui_changed, crop.c:1160-1181). nil when the box is freehand
  public static func moving(_ field: String, to value: Double, values: [String: Double],
                            input: (width: Double, height: Double)) -> [String: Double]? {
    guard let ratio = ratio(d: values["ratio_d"] ?? 0, n: values["ratio_n"] ?? 0, input: input) else { return nil }
    var box = Box(values)
    let keepWidth: Bool, anchor: Anchor
    switch field {
    case "cx": box.w = box.x + box.w - value; box.x = value; keepWidth = true; anchor = .trailing
    case "cw": box.w = value - box.x; keepWidth = true; anchor = .leading
    case "cy": box.h = box.y + box.h - value; box.y = value; keepWidth = false; anchor = .trailing
    case "ch": box.h = value - box.y; keepWidth = false; anchor = .leading
    default: return nil
    }
    guard box.w > 0, box.h > 0 else { return nil }
    return fitted(box, ratio: ratio, input: input, keepWidth: keepWidth, anchor: anchor).params
  }
}
