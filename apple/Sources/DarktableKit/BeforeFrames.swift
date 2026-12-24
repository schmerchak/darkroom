/// the frames of a photo before its edit, and of its edit, as the canvas goes
/// from one to the other. a frame comes when its pass is done, which may be
/// after the edit was asked back: it is kept, as the render loop does not
/// make it a second time
public struct BeforeFrames<Frame> {
  /// it was asked for; the edit stays on the canvas until it is there
  public private(set) var shown = false
  /// it is on the canvas
  public private(set) var onCanvas = false
  /// the photo's while the edit's are on the canvas, and the edit's while
  /// the photo's are
  private var frames: [Frame] = [], editFrames: [Frame] = []
  private var lastGeneration: UInt64?
  /// the edit's geometry as it was asked for, and when `frames` came
  private var geometry: UInt64?, framesGeometry: UInt64?
  private let isWhole: (Frame) -> Bool

  public init(isWhole: @escaping (Frame) -> Bool) { self.isWhole = isWhole }

  /// it is asked for, with `edit` on the canvas: the frames to show at once,
  /// if there are any cropped and turned as the edit is
  public mutating func show(over edit: [Frame], geometry: UInt64?) -> [Frame]? {
    guard !shown else { return nil }
    shown = true
    editFrames = edit
    self.geometry = geometry
    guard geometry != nil, geometry == framesGeometry, !frames.isEmpty else { return nil }
    onCanvas = true
    return frames
  }

  public enum Next {
    /// it was rendered while it was not wanted
    case show([Frame])
    case render
    case nothing
  }

  /// its session was told what the canvas shows, `generation` by now
  public mutating func ready(at generation: UInt64, edit: [Frame]) -> Next {
    guard shown else { return .nothing }
    guard lastGeneration == generation else { return .render }
    guard !onCanvas, !frames.isEmpty else { return .nothing }
    (editFrames, onCanvas) = (edit, true)
    return .show(frames)
  }

  /// true if the frame goes onto the canvas, which has `edit` until then
  public mutating func arrived(_ frame: Frame, generation: UInt64, edit: @autoclosure () -> [Frame]) -> Bool {
    lastGeneration = generation
    framesGeometry = geometry
    guard shown else {
      add(frame, to: &frames)
      return false
    }
    if !onCanvas { editFrames = edit() }
    onCanvas = true
    return true
  }

  /// a frame of the edit: false if it belongs on the canvas
  public mutating func takes(edited frame: Frame) -> Bool {
    guard onCanvas else { return false }
    add(frame, to: &editFrames)
    return true
  }

  /// the edit is asked back: its frames, if the canvas has `current` instead
  public mutating func end(_ current: @autoclosure () -> [Frame]) -> [Frame]? {
    guard shown else { return nil }
    shown = false
    guard onCanvas else { return nil }
    onCanvas = false
    frames = current()
    defer { editFrames = [] }
    return editFrames
  }

  /// it could not be made
  public mutating func failed() { (shown, onCanvas) = (false, false) }

  public func hasRendered(_ generation: UInt64) -> Bool { onCanvas && lastGeneration.map { $0 >= generation } == true }

  private func add(_ frame: Frame, to frames: inout [Frame]) {
    frames = isWhole(frame) ? [frame] : frames.filter(isWhole) + [frame]
  }
}
