import Foundation

/// how the camera took the photo, for the line under Adjust's histogram.
/// what the file does not say is 0 and left out
public struct ExposureInfo: Equatable, Sendable {
  public var iso, focalLength, aperture, shutter: Double

  public init(iso: Double = 0, focalLength: Double = 0, aperture: Double = 0, shutter: Double = 0) {
    self.iso = iso
    self.focalLength = focalLength
    self.aperture = aperture
    self.shutter = shutter
  }

  public struct Item: Equatable, Sendable {
    /// for VoiceOver
    public let name: String
    public let text: String
  }

  /// in Lightroom's order: ISO, focal length, aperture, shutter speed
  public var items: [Item] {
    func item(_ name: String, _ value: Double, _ text: (Double) -> String) -> Item? {
      value.isFinite && value > 0 ? Item(name: name, text: text(value)) : nil
    }
    return [
      item("Sensitivity", iso) { "ISO \(Int($0.rounded()))" },
      item("Focal length", focalLength) { "\(Self.short($0)) mm" },
      item("Aperture", aperture) { "f/\(Self.short($0))" },
      item("Shutter speed", shutter) { "\(Self.seconds($0)) s" },
    ].compactMap { $0 }
  }

  /// at most one decimal, and from 10 on none if it is nearly whole
  private static func short(_ v: Double) -> String {
    let tenths = (v * 10).rounded() / 10
    return v >= 10 && abs(v - v.rounded()) < 0.25 || tenths == tenths.rounded()
      ? String(Int(v.rounded())) : String(format: "%.1f", tenths)
  }

  /// as dt_util_format_exposure (common/utility.c): a fraction below 0.29 s
  /// and where the time is one, decimals otherwise
  private static func seconds(_ t: Double) -> String {
    if t >= 1 { return abs(t - t.rounded()) < 0.05 ? String(Int(t.rounded())) : String(format: "%.1f", t) }
    let inverse = 1 / t
    if t < 0.29 || abs(inverse - inverse.rounded()) < 0.01 { return "1/\(Int(inverse.rounded()))" }
    return String(format: "%.1f", t)
  }
}
