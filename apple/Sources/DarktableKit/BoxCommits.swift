import Foundation

/// the crop boxes on their way to the engine, which works their params out on
/// a worker: another change of the crop made meanwhile starts from the box as
/// drawn, and must not be overwritten by it
public struct BoxCommits {
  private var last = 0, overtaken = 0

  public init() {}

  /// a box is sent: its number
  public mutating func begin() -> Int {
    last += 1
    return last
  }

  /// the crop was changed: whatever is still on its way is not wanted
  public mutating func overtake() { overtaken = last }

  public func isWanted(_ number: Int) -> Bool { number > overtaken }
  /// one still to come would change the crop
  public var hasWanted: Bool { last > overtaken }
  public func isLast(_ number: Int) -> Bool { number == last }
}

/// work put off until what asks for it has stopped for a while. it runs once:
/// then, sooner by now(), or not at all
@MainActor public final class DelayedWork {
  private var work: (() -> Void)?
  private var number = 0
  private let schedule: (@escaping @MainActor () -> Void) -> Void

  public convenience init(delay: TimeInterval) {
    self.init { work in
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
    }
  }

  /// `schedule` runs what it is given after the delay
  init(schedule: @escaping (@escaping @MainActor () -> Void) -> Void) { self.schedule = schedule }

  public var isPending: Bool { work != nil }

  /// in place of what is pending
  public func after(_ work: @escaping () -> Void) {
    self.work = work
    number += 1
    let number = number
    schedule { [weak self] in if self?.number == number { self?.now() } }
  }

  public func now() {
    let work = work
    self.work = nil
    work?()
  }

  public func cancel() { work = nil }
}
