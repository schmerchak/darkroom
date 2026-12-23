/// the photos left behind, whose edits are being saved: nothing waits for them
/// but the same photo opened again, and quitting
@MainActor
public final class ClosingPhotos {
  private var closing: [Int: (serial: Int, task: Task<Void, Never>)] = [:]
  private var serial = 0

  public init() {}

  public var isEmpty: Bool { closing.isEmpty }

  /// `close` saves the photo and lets it go, off the main actor
  public func add(_ photo: Int, _ close: @escaping @MainActor () async -> Void) {
    serial += 1
    let mine = serial, last = closing[photo]?.task
    closing[photo] = (mine, Task {
      await last?.value
      await close()
      if closing[photo]?.serial == mine { closing[photo] = nil }
    })
  }

  /// once the photo is saved, if it is among them
  public func closed(_ photo: Int) async {
    while let task = closing[photo]?.task { await task.value }
  }

  /// once all are
  public func closed() async {
    while let task = closing.first?.value.task { await task.value }
  }
}
