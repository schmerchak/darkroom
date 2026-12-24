/// what quitting would cut short, asked first. in Music's words, which asks
/// the same of an import
public struct QuitQuestion: Equatable, Sendable {
  public let title = "Are you sure you want to quit?"
  public let message: String

  /// `card`: the one being copied from. nil: nothing to ask. adding photos
  /// where they are is not asked about: they stay there
  public init?(isExporting: Bool, card: String?, isImporting: Bool = false) {
    var parts: [String] = []
    if let card {
      parts.append("Photos are being copied from “\(card)”. If you quit now, the copy will be canceled, and the rest will be only on the card.")
    }
    if isImporting { parts.append("Photos are being imported from Photos. If you quit now, the import will be canceled.") }
    if isExporting { parts.append("An export is in progress. If you quit now, the export will be canceled.") }
    guard !parts.isEmpty else { return nil }
    message = parts.joined(separator: "\n\n")
  }
}
