import Testing
@testable import DarktableKit

struct ListBatchesTests {
  // a frame takes whole modules up to the budget of rows
  @Test func takesWholeModulesUpToTheBudget() {
    #expect(ListBatches.next(after: 0, rows: [1, 1, 1, 1, 1, 1], budget: 4) == 4)
    #expect(ListBatches.next(after: 4, rows: [1, 1, 1, 1, 1, 1], budget: 4) == 6)
  }

  // an open module counts its settings' rows, and goes in alone when it
  // is over the budget by itself, so the list always grows
  @Test func aLargeModuleGoesInAlone() {
    #expect(ListBatches.next(after: 0, rows: [1, 6, 1], budget: 4) == 1)
    #expect(ListBatches.next(after: 1, rows: [1, 6, 1], budget: 4) == 2)
    #expect(ListBatches.next(after: 2, rows: [1, 6, 1], budget: 4) == 3)
  }

  @Test func staysAtTheEnd() {
    #expect(ListBatches.next(after: 3, rows: [1, 1, 1], budget: 4) == 3)
    #expect(ListBatches.next(after: 0, rows: [], budget: 4) == 0)
  }
}
