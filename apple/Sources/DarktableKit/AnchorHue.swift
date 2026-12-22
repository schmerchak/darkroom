import CDTEngine
import Foundation

/// color harmonizer's anchor hue (colorharmonizer.c). the param is a
/// darktable UCS hue, 0 to 1; darktable shows it as a hue on the RYB
/// (painter's) wheel in degrees (gui_update, :1213), and processing rounds
/// that to whole degrees (get_harmony_nodes, :279-281). the slider shows
/// whole degrees, then, and puts back the stored value that shows as
/// exactly the degree set. darktable's own slider writes the nearest of 720
/// UCS steps instead (_ryb_to_ucs_fast), which can show and apply a degree
/// off
public enum AnchorHue {
  public static let op = "colorharmonizer"
  public static let field = "anchor_hue"
  public static let range = 0.0...359.0

  public struct RGB: Sendable, Equatable {
    public let r, g, b: Double
  }

  /// the RYB hue darktable shows for a stored value, in degrees, 0 to 360
  public static func degrees(stored: Double) -> Double {
    Double(dte_colorharmonizer_ryb_hue(Float(stored))) * 360
  }

  /// the stored value that shows as `degrees`
  public static func stored(degrees: Double) -> Double {
    let turns = degrees / 360
    return Double(dte_colorharmonizer_ucs_hue(Float(turns - turns.rounded(.down))))
  }

  /// the whole degrees processing applies
  public static func applied(stored: Double) -> Int {
    // NaN or an infinity has no hue: 0, red
    (degrees(stored: stored).rounded(.toNearestOrAwayFromZero).integer() ?? 0) % 360
  }

  public static func format(stored: Double) -> String { "\(applied(stored: stored))°" }

  /// the display sRGB (encoded, 0 to 1) darktable paints a stored hue
  /// with: a mid-light color of it, at 85% of the most chroma sRGB holds
  /// (_hue_to_srgb, colorharmonizer.c:779)
  public static func color(stored: Double) -> RGB {
    var rgb: [Float] = [0, 0, 0]
    dte_colorharmonizer_hue_color(Float(stored), &rgb)
    return RGB(r: Double(rgb[0]), g: Double(rgb[1]), b: Double(rgb[2]))
  }

  public static func color(degrees: Double) -> RGB { color(stored: stored(degrees: degrees)) }

  /// the slider's track: the color of every whole degree, 0 to 360
  public static let track: [RGB] = (0...360).map { color(degrees: Double($0)) }
}
