import Foundation
import Observation

/// what runs behind the window and what came of it: the newest as a toast for a
/// few seconds, and all of it in a history until the app ends. a feature has a
/// `line()` for what it does, or one message to `post`
@MainActor @Observable
public final class Notifications {
  /// a button of a message
  public struct Offer: Identifiable {
    public let title: String
    public let help: String?
    /// the files it is about: without any of them it goes
    let files: [String]
    /// else it goes, as what it was for is over. asked as the button is drawn
    let applies: @MainActor () -> Bool
    let perform: @MainActor () -> Void
    fileprivate(set) var isGone = false
    public var id: String { title }

    public init(_ title: String, help: String? = nil, files: [String] = [], applies: @escaping @MainActor () -> Bool = { true },
                perform: @escaping @MainActor () -> Void) {
      (self.title, self.help, self.files, self.applies, self.perform) = (title, help, files, applies, perform)
    }
  }

  public struct Message {
    public let text: String
    /// lines of their own below it, which is a headline then
    public let details: [String]
    /// it did not go as asked. unseen, it leaves a mark
    public let isProblem: Bool
    /// for a list of their own
    public let failures: [FileFailure]
    public fileprivate(set) var offers: [Offer]

    public init(_ text: String, details: [String] = [], isProblem: Bool = false, failures: [FileFailure] = [], offers: [Offer] = []) {
      (self.text, self.details, self.isProblem, self.failures, self.offers) = (text, details, isProblem, failures, offers)
    }
  }

  public struct Stop {
    public let title: String
    public let help: String
    let perform: @MainActor () -> Void

    public init(_ title: String = "Stop", help: String, perform: @escaping @MainActor () -> Void) {
      (self.title, self.help, self.perform) = (title, help, perform)
    }
    @MainActor public func callAsFunction() { perform() }
  }

  public struct Progress {
    public let text: String
    /// nil while no one knows how much there is
    public let fraction: Double?
    public let stop: Stop?
  }

  public struct Entry: Identifiable {
    public enum Content {
      case running(Progress)
      case said(Message)
    }
    public let id: Int
    public fileprivate(set) var content: Content
    /// it began, and then it ended
    public fileprivate(set) var date = Date.now
    public fileprivate(set) var isSeen = false

    public var progress: Progress? { if case .running(let progress) = content { progress } else { nil } }
    public var message: Message? { if case .said(let message) = content { message } else { nil } }
    public var isRunning: Bool { progress != nil }
  }

  /// how far all that runs is
  public enum Ring: Equatable, Sendable {
    case none
    /// it cannot be told
    case unknown
    case part(Double)
  }

  /// why the toast stays
  public enum Hold: Sendable { case pointer, focus }

  /// newest first, by when they began or ended
  private var entries: [Entry] = []
  private var toastID: Int?
  /// the history is open
  public private(set) var isOpen = false
  /// the one it was opened for, by a click on its toast
  public private(set) var target: Int?
  /// those whose failures are listed in the history
  public private(set) var unfolded: Set<Int> = []
  /// nothing is to show over the photo: what comes is in the history only
  public var isHidden = false {
    didSet {
      guard isHidden else { return }
      close()
      fold()
    }
  }

  /// the one time of all toasts
  @ObservationIgnored public var toastStays: Duration
  /// something new to say aloud
  @ObservationIgnored public var onNews: ((_ text: String, _ isProblem: Bool) -> Void)?

  @ObservationIgnored private var folding: Task<Void, Never>?
  @ObservationIgnored private var holds: Set<Hold> = []
  /// news that came while the toast was held
  @ObservationIgnored private var waiting: Int?
  @ObservationIgnored private var last = 0
  /// ended while others ran: the ring does not go back for them
  private var ended = 0
  private static let most = 100
  private nonisolated static let queue = DispatchQueue(label: "notifications", qos: .userInitiated)

  public init(toastStays: Duration = .seconds(5)) { self.toastStays = toastStays }

  // MARK: what a feature tells

  /// of one feature, which does one thing at a time
  @MainActor public final class Line {
    private let all: Notifications
    private var entry: Int?
    private var said: Int?
    fileprivate init(_ all: Notifications) { self.all = all }

    /// it began, or is further
    public func running(_ text: String, _ fraction: Double? = nil, stop: Stop? = nil) {
      let progress = Progress(text: text, fraction: fraction.map { min(max($0, 0), 1) }, stop: stop)
      if let entry { all.update(entry, progress) } else { entry = all.begin(progress) }
    }

    /// what came of it. nil: there is nothing to tell
    public func ended(_ message: Message? = nil) {
      if let entry { all.end(entry, message) } else if let message { said = all.post(message) }
      entry = nil
    }

    /// what ended() told without a running() before it is no longer so
    public func withdraw() {
      if let said { all.remove(said) }
      said = nil
    }
  }

  public func line() -> Line { Line(self) }

  @discardableResult public func post(_ message: Message) -> Int {
    let id = nextID()
    say(message, as: id)
    return id
  }

  private func remove(_ id: Int) {
    entries.removeAll { $0.id == id }
    if waiting == id { waiting = nil }
    if toastID == id { fold() }
  }

  private func nextID() -> Int {
    last += 1
    return last
  }

  private func begin(_ progress: Progress) -> Int {
    let id = nextID()
    entries.insert(Entry(id: id, content: .running(progress)), at: 0)
    news(id, progress.text, isProblem: false)
    return id
  }

  private func update(_ id: Int, _ progress: Progress) {
    guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
    entries[i].content = .running(progress)
  }

  private func end(_ id: Int, _ message: Message?) {
    if message == nil { remove(id) } else { entries.removeAll { $0.id == id } }
    ended = entries.contains(where: \.isRunning) ? ended + 1 : 0
    if let message { say(message, as: id) }
  }

  private func say(_ message: Message, as id: Int) {
    entries.insert(Entry(id: id, content: .said(message)), at: 0)
    if let oldest = entries.lastIndex(where: { !$0.isRunning }), entries.count > Self.most { entries.remove(at: oldest) }
    news(id, ([message.text] + message.details).joined(separator: " "), isProblem: message.isProblem)
  }

  private func news(_ id: Int, _ text: String, isProblem: Bool) {
    onNews?(text, isProblem)
    if isOpen { return see { $0 == id } }
    guard !isHidden else { return }
    // not from under the pointer
    if !holds.isEmpty, let toastID, toastID != id { waiting = id } else { showToast(id) }
  }

  // MARK: the toast

  public var toast: Entry? { toastID.flatMap { id in entries.first { $0.id == id } } }

  private func showToast(_ id: Int) {
    toastID = id
    foldLater()
  }

  private func foldLater() {
    folding?.cancel()
    guard holds.isEmpty else { return }
    folding = Task { [weak self, toastStays] in
      try? await Task.sleep(for: toastStays)
      if !Task.isCancelled { self?.fold() }
    }
  }

  private func fold() {
    folding?.cancel()
    holds = []
    waiting = nil
    if toastID != nil { toastID = nil }
  }

  /// it stays while the user is at it, and its time starts over after that
  public func hold(_ hold: Hold, _ on: Bool) {
    guard toastID != nil, holds.contains(hold) != on else { return }
    if on { holds.insert(hold) } else { holds.remove(hold) }
    if holds.isEmpty, let next = waiting {
      waiting = nil
      showToast(next)
    } else {
      foldLater()
    }
  }

  // MARK: the button

  public var ring: Ring {
    let running = entries.compactMap(\.progress)
    guard !running.isEmpty else { return .none }
    let known = running.compactMap(\.fraction)
    guard !known.isEmpty else { return .unknown }
    return .part((Double(ended) + known.reduce(0, +)) / Double(ended + running.count))
  }

  /// a problem went by that may not have been read
  public var hasUnseen: Bool { entries.contains { $0.message?.isProblem == true && !$0.isSeen && $0.id != toastID } }

  // MARK: the history

  /// what runs, and then the rest, each newest first
  public var history: [Entry] { entries.filter(\.isRunning) + entries.filter { !$0.isRunning } }
  public var canClear: Bool { entries.contains { !$0.isRunning } }

  public func open(at entry: Int? = nil) {
    guard !isOpen else { return }
    target = entry
    unfolded = []
    isOpen = true
    fold()
    see { _ in true }
    findFiles()
  }

  public func close() { if isOpen { isOpen = false } }

  /// the failures of one, listed or not
  public func toggleFailures(of entry: Int) { unfolded.formSymmetricDifference([entry]) }

  /// those of the files that are there. on a worker: a disk may be slow to answer
  public nonisolated static func existing(_ paths: [String]) async -> Set<String> {
    await queue.run { Set(paths.filter { $0.hasPrefix("/") && FileManager.default.fileExists(atPath: $0) }) }
  }

  public func clear() { entries.removeAll { !$0.isRunning } }

  private func see(_ which: (Int) -> Bool) {
    for i in entries.indices where !entries[i].isSeen && !entries[i].isRunning && which(entries[i].id) { entries[i].isSeen = true }
  }

  // MARK: what a message offers

  public func offers(of entry: Entry) -> [Offer] { entry.message?.offers.filter { !$0.isGone && $0.applies() } ?? [] }

  public func take(_ offer: Offer) {
    close()
    offer.perform()
  }

  /// are the files still there?
  private func findFiles() {
    for entry in entries {
      for (n, offer) in (entry.message?.offers ?? []).enumerated() where !offer.files.isEmpty {
        let files = offer.files
        Task { [weak self] in
          let isGone = await Self.existing(files).isEmpty
          guard let self, isGone != offer.isGone, let i = entries.firstIndex(where: { $0.id == entry.id }),
                case .said(var message) = entries[i].content else { return }
          message.offers[n].isGone = isGone
          entries[i].content = .said(message)
        }
      }
    }
  }
}
