/// images asked to open, one after another. each open waits for those
/// asked before it, so the engine opens one image at a time and they
/// finish in the order asked; the last asked for wins: once another is
/// asked for, `latest` answers false and the earlier one is shown no more
@MainActor
public final class OpenQueue {
  private var asked = 0
  private var tail: Task<Void, Never>?
  /// an open waiting for its rest
  private var resting: Task<Void, Never>?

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

  /// the same once nothing else was asked for during `rest`: photos stepped
  /// past are not opened at all. enqueue(_:) runs one that is no longer the
  /// last, which has to say so
  public func enqueue(after rest: Duration, _ open: @escaping @MainActor (_ latest: @escaping @MainActor () -> Bool) async -> Void) {
    asked += 1
    let ticket = asked
    resting?.cancel()
    resting = Task { @MainActor [weak self] in
      if rest > .zero { try? await Task.sleep(for: rest) }
      guard let self, asked == ticket else { return }
      asked -= 1
      enqueue { latest in if latest() { await open(latest) } }
    }
  }

  /// what was asked for is not wanted any more
  public func cancel() { asked += 1 }

  /// once every open asked for so far, and since, has run
  public func finished() async {
    while true {
      let (resting, tail) = (resting, tail)
      await resting?.value
      await tail?.value
      if resting == self.resting, tail == self.tail { return }
    }
  }
}
