import Testing
@testable import DarktableKit

struct ListBatchesTests {
  // rows go in in list order: whole modules while the rows allowed so far
  // last
  @Test func listsWholeModulesWhileTheRowsLast() {
    #expect(ListBatches.shown(rows: [1, 1, 1, 1, 1, 1], allowed: 4) == .init(items: 4, partial: nil))
    #expect(ListBatches.shown(rows: [1, 1, 1, 1, 1, 1], allowed: 8) == .init(items: 6, partial: nil))
  }

  // an open module's header goes in first, then its settings over the
  // next frames: no frame sizes a whole open module at once
  @Test func anOpenModuleGoesInHeaderFirst() {
    #expect(ListBatches.shown(rows: [9, 1], allowed: 1) == .init(items: 1, partial: 0))
    #expect(ListBatches.shown(rows: [9, 1], allowed: 4) == .init(items: 1, partial: 3))
    #expect(ListBatches.shown(rows: [9, 1], allowed: 9) == .init(items: 1, partial: nil))
    #expect(ListBatches.shown(rows: [9, 1], allowed: 10) == .init(items: 2, partial: nil))
    #expect(ListBatches.shown(rows: [1, 6, 1], allowed: 4) == .init(items: 2, partial: 2))
  }

  @Test func emptyAndNothingAllowed() {
    #expect(ListBatches.shown(rows: [], allowed: 4) == .init(items: 0, partial: nil))
    #expect(ListBatches.shown(rows: [3], allowed: 0) == .init(items: 0, partial: nil))
  }
}
