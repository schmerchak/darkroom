/// a press on a photo in the grid or the filmstrip, which selects, or may
/// begin a drag
public struct PhotoPress: Sendable {
  public let photo: Int
  private let last: PhotoSelection
  private let hasKeys: Bool

  /// `last`: what was selected before it. `hasKeys`: Command or Shift is held
  public init(on photo: Int, _ last: PhotoSelection, hasKeys: Bool) {
    (self.photo, self.last, self.hasKeys) = (photo, last, hasKeys)
  }

  /// it selects just that one of several, and only as it is let go: they may
  /// be dragged
  public var waits: Bool { !hasKeys && last.photos.count > 1 && last.photos.contains(photo) }

  /// what is selected once it is a drag; `now`: by the press. a selected photo
  /// takes the others along, and another one goes alone: that it was selected
  /// is taken back
  public func dragged(from now: PhotoSelection) -> PhotoSelection {
    hasKeys && now.photos.contains(photo) ? now : last
  }
}
