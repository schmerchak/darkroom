/// what is asked for is done one after another, in that order
@MainActor
final class SerialWork {
  private var last: Task<Void, Never>?
  /// what is under way counts, until it is done
  private(set) var waiting = 0
  var isRunning: Bool { waiting > 0 }

  func add(_ run: @escaping @MainActor () async -> Void) {
    waiting += 1
    last = Task { [last] in
      await last?.value
      await run()
      waiting -= 1
    }
  }

  /// once nothing is under way or waiting, what was added meanwhile too
  func finished() async { while isRunning, let last { await last.value } }
}
