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

/// whether there is nothing the user has to hear of
extension Exporting.Phase {
  public var endedWell: Bool { if case .finished(let result) = self { result.problems.isEmpty } else { false } }
}
extension CardCopying.Phase {
  public var endedWell: Bool {
    guard case .finished(let report, _) = self else { return false }
    return report.isSafeToEject && report.notBackedUp == 0 && report.problems.isEmpty && report.library.failures.isEmpty
  }
}
extension PhotosImporting.Phase {
  public var endedWell: Bool { if case .finished(let report) = self { report.problems.isEmpty } else { false } }
}
