import CoreGraphics

/// the lines crop mode draws over the box while it is held, as
/// Lightroom's crop overlays, which O steps through
public enum CropGuide: String, CaseIterable, Identifiable, Sendable {
  case thirds
  case goldenRatio
  case grid
  case none

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .thirds: "Thirds"
    case .goldenRatio: "Golden Ratio"
    case .grid: "Grid"
    case .none: "None"
    }
  }

  /// the next one O gives, round to the first
  public var next: CropGuide {
    let all = Self.allCases
    return all[(all.firstIndex(of: self)! + 1) % all.count]
  }

  /// where its lines cross `box`, as x and y positions
  public func lines(_ box: CGRect) -> (vertical: [Double], horizontal: [Double]) {
    switch self {
    case .thirds: return CropBox.thirds(box)
    case .goldenRatio:
      // the box divided at the golden section from either side: 0.382
      // and 0.618 of the way across
      let a = 1 / (Self.phi * Self.phi), b = 1 / Self.phi
      return ([box.minX + box.width * a, box.minX + box.width * b],
              [box.minY + box.height * a, box.minY + box.height * b])
    case .grid: return CropOverlay.fineGrid(box)
    case .none: return ([], [])
    }
  }

  static let phi = (1 + 5.0.squareRoot()) / 2

  /// the preference it is kept under
  public static let key = "cropGuide"
}
