import Observation

/// what stands in the inspector while a photo opens. the last photo's panel
/// stays until the next one's can take its place at once; only an open that
/// takes noticeably long shows a skeleton, and with no panel to keep it
/// shows from the start
@MainActor @Observable
public final class PanelHold {
  public enum Shows: Equatable, Sendable { case nothing, skeleton, panel }
  private enum Stage { case none, opening, open }

  /// no panel is there to keep: none was yet, or its photo could not be opened
  private var stage = Stage.none
  /// the photo in the window is not open yet: the panel is the last one's
  public private(set) var isWaiting = false
  @ObservationIgnored private let delay: Duration
  @ObservationIgnored private var late: Task<Void, Never>?

  /// `delay`: how long the last photo's panel stays
  public init(delay: Duration) { self.delay = delay }

  /// a photo was asked for. the delay starts anew with each, so that photos
  /// flipped through leave the panel alone
  public func asked() {
    if !isWaiting { isWaiting = true }
    late?.cancel()
    late = nil
    guard stage == .open else {
      if stage == .none { stage = .opening }
      return
    }
    late = Task { [weak self, delay] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, let self else { return }
      stage = .opening
    }
  }

  /// it is open, and what the panel reads is its own
  public func arrived() { end(.open) }

  /// it cannot be opened: nothing is coming
  public func failed() { end(.none) }

  /// `filled`: the pane has all its rows
  public func shows(filled: Bool) -> Shows {
    switch stage {
    case .none: .nothing
    case .opening: .skeleton
    case .open: filled ? .panel : .skeleton
    }
  }

  private func end(_ stage: Stage) {
    late?.cancel()
    late = nil
    if isWaiting { isWaiting = false }
    if self.stage != stage { self.stage = stage }
  }
}
