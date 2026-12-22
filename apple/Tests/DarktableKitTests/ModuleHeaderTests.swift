import Testing
@testable import DarktableKit

struct ModuleHeaderTests {
  // a click on one module's disclosure opens or closes that module only
  @Test func aClickOpensOrClosesOneModule() {
    let listed = ["exposure#0", "sigmoid#0", "colorin#0"]
    #expect(ModuleHeader.expanded(["exposure#0"], setting: "sigmoid#0", open: true, listed: listed, all: false)
            == ["exposure#0", "sigmoid#0"])
    #expect(ModuleHeader.expanded(["exposure#0"], setting: "exposure#0", open: false, listed: listed, all: false) == [])
  }

  // Option-click gives every listed module the state the clicked one
  // goes to, and leaves the modules not listed now as they were
  @Test func optionClickSetsEveryListedModule() {
    let listed = ["exposure#0", "sigmoid#0", "colorin#0"]
    #expect(ModuleHeader.expanded(["exposure#0", "crop#0"], setting: "sigmoid#0", open: true, listed: listed, all: true)
            == ["exposure#0", "sigmoid#0", "colorin#0", "crop#0"])
    #expect(ModuleHeader.expanded(["exposure#0", "crop#0"], setting: "exposure#0", open: false, listed: listed, all: true)
            == ["crop#0"])
  }

  // opening an open module, or closing a closed one, changes nothing
  // (the arrow keys: right opens, left closes)
  @Test func settingTheSameStateChangesNothing() {
    let listed = ["exposure#0", "sigmoid#0"]
    #expect(ModuleHeader.expanded(["exposure#0"], setting: "exposure#0", open: true, listed: listed, all: false)
            == ["exposure#0"])
    #expect(ModuleHeader.expanded([], setting: "exposure#0", open: false, listed: listed, all: false) == [])
    #expect(ModuleHeader.expanded([], setting: "sigmoid#0", open: true, listed: listed, all: true)
            == ["exposure#0", "sigmoid#0"])
  }

  // each trailing control has a slot of its own, in a fixed order, so
  // none moves when another shows or hides
  @Test func trailingSlotsAreFixed() {
    #expect(ModuleHeader.Slot.allCases == [.reset, .more, .disclosure])
    #expect(ModuleHeader.slotWidth >= 20)
  }
}
