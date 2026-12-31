import Foundation
import Testing
@testable import DarktableKit

@MainActor
struct NotificationsTests {
  typealias Message = Notifications.Message
  /// a toast that stays, or goes at once
  let stay = Notifications(toastStays: .seconds(600)), go = Notifications(toastStays: .milliseconds(1))

  func texts(_ all: Notifications) -> [String] { all.history.map { $0.progress?.text ?? $0.message?.text ?? "" } }
  func shown(_ all: Notifications) -> String? { all.toast.map { $0.progress?.text ?? $0.message?.text ?? "" } }

  @Test func aMessageIsAToastAndThenHistory() async {
    go.post(Message("Done."))
    #expect(shown(go) == "Done.")
    await until { go.toast == nil }
    #expect(texts(go) == ["Done."] && !go.hasUnseen && go.ring == .none)
  }

  @Test func aTasksToastBecomesItsResult() {
    let line = stay.line()
    line.running("1 of 2", 0)
    let id = stay.toast?.id
    line.running("2 of 2", 0.5)
    #expect(shown(stay) == "2 of 2" && stay.ring == .part(0.5))
    line.ended(Message("Done."))
    #expect(stay.toast?.id == id && shown(stay) == "Done." && texts(stay) == ["Done."] && stay.ring == .none)
    // the next one is another
    line.running("Again")
    #expect(stay.toast?.id != id && texts(stay) == ["Again", "Done."])
    // and tells nothing
    line.ended()
    #expect(stay.toast == nil && texts(stay) == ["Done."])
  }

  @Test func whatIsNoLongerSoGoes() {
    let line = stay.line()
    line.ended(Message("Not saved."))
    stay.post(Message("Done."))
    line.withdraw()
    #expect(texts(stay) == ["Done."] && shown(stay) == "Done.")
    line.ended(Message("Not saved."))
    line.withdraw()
    line.withdraw()
    #expect(stay.toast == nil && texts(stay) == ["Done."])
  }

  @Test func aRunningTaskFoldsAndItsResultUnfolds() async {
    let line = go.line()
    line.running("1 of 2", 0)
    await until { go.toast == nil }
    line.running("2 of 2", 0.5)
    #expect(go.toast == nil && go.ring == .part(0.5))
    line.ended(Message("Done."))
    #expect(shown(go) == "Done.")
  }

  @Test func theNewestIsTheToast() {
    let a = stay.line(), b = stay.line()
    a.running("a")
    b.running("b")
    #expect(shown(stay) == "b")
    a.running("a, further")
    #expect(shown(stay) == "b" && texts(stay) == ["b", "a, further"])
    a.ended(Message("a is done"))
    #expect(shown(stay) == "a is done" && texts(stay) == ["b", "a is done"])
    // of one that is not shown
    b.ended()
    #expect(shown(stay) == "a is done")
  }

  @Test func heldItStays() async {
    go.toastStays = .milliseconds(60)
    go.post(Message("one"))
    go.hold(.pointer, true)
    go.hold(.focus, true)
    go.post(Message("two"))
    go.hold(.pointer, false)
    try? await Task.sleep(for: .milliseconds(150))
    #expect(shown(go) == "one")
    go.hold(.focus, false)
    #expect(shown(go) == "two")
    await until { go.toast == nil }
    // a hold does not outlast its toast
    go.post(Message("three"))
    go.hold(.pointer, true)
    go.open()
    go.close()
    go.post(Message("four"))
    await until { go.toast == nil }
  }

  @Test func heldItStillBecomesItsResult() {
    let line = stay.line()
    line.running("a")
    stay.hold(.pointer, true)
    line.ended(Message("done"))
    #expect(shown(stay) == "done")
  }

  @Test func theRingIsOfAllThatRuns() {
    let a = stay.line(), b = stay.line()
    a.running("a")
    #expect(stay.ring == .unknown)
    b.running("b", 0.5)
    #expect(stay.ring == .part(0.25))
    a.running("a", 1.5)
    #expect(stay.ring == .part(0.75))
    // it does not go back as one of them ends
    a.ended(Message("done"))
    #expect(stay.ring == .part(0.75))
    b.ended()
    #expect(stay.ring == .none)
    a.running("a", 0)
    #expect(stay.ring == .part(0))
  }

  @Test func aProblemLeavesAMarkUntilItIsSeen() async {
    let bad = Message("bad", isProblem: true)
    go.post(bad)
    // it is there to be read
    #expect(!go.hasUnseen)
    await until { go.toast == nil }
    #expect(go.hasUnseen)
    go.open()
    #expect(!go.hasUnseen)
    // it comes into the open history
    go.post(bad)
    #expect(go.toast == nil && !go.hasUnseen)
    go.close()
    #expect(!go.hasUnseen)
    // another took its place
    stay.post(bad)
    stay.post(Message("good"))
    #expect(stay.hasUnseen)
    stay.clear()
    #expect(!stay.hasUnseen)
  }

  @Test func hiddenItIsInTheHistoryOnly() {
    stay.post(Message("before"))
    stay.isHidden = true
    #expect(stay.toast == nil)
    stay.post(Message("bad", isProblem: true))
    #expect(stay.toast == nil && stay.hasUnseen)
    stay.isHidden = false
    #expect(stay.toast == nil && texts(stay) == ["bad", "before"])
  }

  @Test func clearLeavesWhatRuns() {
    let line = stay.line()
    line.running("a")
    #expect(!stay.canClear)
    stay.post(Message("b"))
    stay.clear()
    #expect(texts(stay) == ["a"] && !stay.canClear && stay.toast == nil)
    line.ended(Message("done"))
    #expect(shown(stay) == "done")
  }

  @Test func anOfferGoesOnceItDoesNotApply() async throws {
    let folder = emptyFolder(), file = folder.appending(path: "a.jpg")
    makeFile(file)
    var applies = true, taken = 0
    stay.post(Message("m", offers: [.init("Show in Finder", files: [file.path]) {}, .init("Go On", applies: { applies }) { taken += 1 }]))
    func offers() -> [String] { stay.history.flatMap { stay.offers(of: $0) }.map(\.title) }
    #expect(offers() == ["Show in Finder", "Go On"])
    stay.open()
    stay.take(try #require(stay.offers(of: stay.history[0]).last))
    #expect(taken == 1 && !stay.isOpen)
    applies = false
    #expect(offers() == ["Show in Finder"])
    try FileManager.default.removeItem(at: file)
    stay.open()
    await until { offers().isEmpty }
    // it is back
    stay.close()
    makeFile(file)
    stay.open()
    await until { offers() == ["Show in Finder"] }
  }

  @Test func theHistoryOpensAtTheToastAndListsFailures() async {
    stay.post(Message("old"))
    let id = stay.toast?.id
    stay.post(Message("new"))
    stay.open(at: id)
    #expect(stay.target == id && stay.unfolded.isEmpty)
    stay.toggleFailures(of: id ?? 0)
    #expect(stay.unfolded == [id])
    stay.toggleFailures(of: id ?? 0)
    #expect(stay.unfolded.isEmpty)
    // each time as if for the first
    stay.toggleFailures(of: id ?? 0)
    stay.close()
    stay.open()
    #expect(stay.target == nil && stay.unfolded.isEmpty)
    let file = emptyFolder().appending(path: "a.jpg")
    makeFile(file)
    #expect(await Notifications.existing([file.path, "/none/b.jpg", "a.jpg", ""]) == [file.path])
  }

  @Test func eachIsSaidOnce() {
    var said: [String] = []
    stay.onNews = { text, isProblem in said.append(text + (isProblem ? "!" : "")) }
    let line = stay.line()
    line.running("1 of 2", 0)
    line.running("2 of 2", 0.5)
    line.ended(Message("Done.", details: ["One failed."], isProblem: true))
    #expect(said == ["1 of 2", "Done. One failed.!"])
  }

  @Test func theOldestGoAndWhatRunsStays() {
    let line = stay.line()
    line.running("a")
    for i in 0..<150 { stay.post(Message("\(i)")) }
    #expect(stay.history.count == 100 && texts(stay).first == "a" && texts(stay)[1] == "149")
  }
}
