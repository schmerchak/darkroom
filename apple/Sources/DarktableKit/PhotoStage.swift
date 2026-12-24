/// what the canvas has of the open photo
public enum PhotoStage: Sendable {
  /// the last photo's frames are still up, as gray between two would flash
  case lastPhoto
  /// the last photo went, and nothing took its place
  case nothing
  case preview, render

  /// a preview stands in for the first render, and a better one for it. not
  /// for a zoomed render, nor under the last photo's, which it replaces
  public var takesPreview: Bool { self != .render }
}
