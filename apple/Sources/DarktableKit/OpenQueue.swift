/// images asked to open, one after another. each open waits for those
/// asked before it, so the engine opens one image at a time and they
/// finish in the order asked; the last asked for wins: once another is
/// asked for, `latest` answers false and the earlier one is shown no more
@MainActor
public final class OpenQueue {
  private var asked = 0
  private var tail: Task<Void, Never>?

  public init() {}

  /// an open, run after every one asked for before it. `latest()` says
  /// whether it is still the last asked for
  public func enqueue(_ open: @escaping @MainActor (_ latest: @escaping @MainActor () -> Bool) async -> Void) {
    asked += 1
    let ticket = asked
    let before = tail
    tail = Task { @MainActor [weak self] in
      await before?.value
      await open { self?.asked == ticket }
    }
  }

  /// once every open asked for so far, and since, has run
  public func finished() async {
    while let tail {
      await tail.value
      if tail == self.tail { return }
    }
  }
}
