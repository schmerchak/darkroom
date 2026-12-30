/// what a photo's context menu has, in the grid, in the filmstrip and on the
/// canvas. each is in the menu bar too, where what does not apply is dimmed
public enum PhotoCommand: Sendable {
  case pick, reject, unflag, rating, label, addToAlbum, removeFromAlbum, copySettings, pasteSettings, export, showInFinder, locate, trash

  static let groups: [[PhotoCommand]] = [
    [.pick, .reject, .unflag, .rating, .label],
    [.addToAlbum, .removeFromAlbum, .copySettings, .pasteSettings],
    [.export, .showInFinder, .locate, .trash],
  ]

  /// the photos a menu is for
  public struct Subject: Equatable, Sendable {
    /// theirs, each once
    public var flags: Set<PhotoFlag>
    /// an album is shown, which they are in
    public var inAlbum: Bool
    public var canCopySettings: Bool
    public var canPasteSettings: Bool
    /// no other export is running
    public var canExport: Bool
    /// one of them has a file, as far as is known
    public var hasFile: Bool
    public var isOne: Bool

    public init(flags: Set<PhotoFlag>, inAlbum: Bool, canCopySettings: Bool, canPasteSettings: Bool, canExport: Bool, hasFile: Bool, isOne: Bool = true) {
      (self.flags, self.inAlbum, self.canExport, self.hasFile, self.isOne) = (flags, inAlbum, canExport, hasFile, isOne)
      (self.canCopySettings, self.canPasteSettings) = (canCopySettings, canPasteSettings)
    }
  }

  func applies(to subject: Subject) -> Bool {
    switch self {
    // one they all have would change nothing
    case .pick: subject.flags != [.pick]
    case .reject: subject.flags != [.reject]
    case .unflag: subject.flags != [.none]
    case .removeFromAlbum: subject.inAlbum
    case .copySettings: subject.canCopySettings
    case .pasteSettings: subject.canPasteSettings
    case .export: subject.canExport
    case .showInFinder: subject.hasFile
    case .locate: subject.isOne && !subject.hasFile
    case .rating, .label, .addToAlbum, .trash: true
    }
  }

  /// what applies, a divider between the groups
  public static func groups(for subject: Subject) -> [[PhotoCommand]] {
    groups.map { $0.filter { $0.applies(to: subject) } }.filter { !$0.isEmpty }
  }
}
