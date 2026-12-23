import Testing
@testable import DarktableKit

struct ModuleFocusTests {
  // imageop.c:3022-3042: an opened module takes the focus, a closed one
  // drops it if it had it
  @Test func openingTakesTheFocusAndClosingDropsIt() {
    var f = ModuleFocus()
    f.disclosed("exposure#0", open: true)
    #expect(f.id == "exposure#0")
    f.disclosed("sigmoid#0", open: true)
    #expect(f.id == "sigmoid#0")
    f.disclosed("exposure#0", open: false)
    #expect(f.id == "sigmoid#0")
    f.disclosed("sigmoid#0", open: false)
    #expect(f.id == nil)
  }

  // Option-click closes every module: the focused one is among them
  @Test func closingEveryModuleDropsTheFocus() {
    var f = ModuleFocus(id: "exposure#0")
    f.disclosed("sigmoid#0", open: false, all: true)
    #expect(f.id == nil)
    f.disclosed("sigmoid#0", open: true, all: true)
    #expect(f.id == "sigmoid#0")
  }

  // the keyboard focus on a header grants the module focus, and a module
  // closed from there keeps it: its header still has the keys
  @Test func theHeaderWithTheKeyboardKeepsTheFocus() {
    var f = ModuleFocus()
    f.keyboard("sigmoid#0", true)
    #expect(f.id == "sigmoid#0")
    f.disclosed("sigmoid#0", open: false)
    #expect(f.id == "sigmoid#0")
    // the keys gone elsewhere, the module keeps the focus until it closes
    f.keyboard("sigmoid#0", false)
    #expect(f.id == "sigmoid#0")
    f.disclosed("sigmoid#0", open: false)
    #expect(f.id == nil)
  }

  // Tab from one header to the next: the next one's grant may come before
  // the last one's loss
  @Test func aLateLossLeavesTheNextHeaderItsKeys() {
    var f = ModuleFocus()
    f.keyboard("sigmoid#0", true)
    f.keyboard("exposure#0", true)
    f.keyboard("sigmoid#0", false)
    f.disclosed("exposure#0", open: false)
    #expect(f.id == "exposure#0")
  }

  // bauhaus.c _request_focus: working a module's control focuses it. the
  // row that was worked is in an open module
  @Test func anEditFocusesAnOpenModule() {
    var f = ModuleFocus(id: "exposure#0")
    f.edited("sigmoid#0", expanded: ["exposure#0"])
    #expect(f.id == "exposure#0")
    f.edited("sigmoid#0", expanded: ["exposure#0", "sigmoid#0"])
    #expect(f.id == "sigmoid#0")
  }

  // darkroom.c _find_focus_instance and 4025-4045: the same module of the
  // next image, an instance that is on first, then the lowest number, and
  // only while it is open
  @Test func anotherImageKeepsTheModule() {
    let modules = [ModuleFocus.Candidate(id: "exposure#1", op: "exposure", instance: 1, enabled: true),
                   .init(id: "exposure#0", op: "exposure", instance: 0, enabled: false),
                   .init(id: "sigmoid#0", op: "sigmoid", instance: 0, enabled: true)]
    var f = ModuleFocus(id: "exposure#0")
    f.imageOpened(modules, expanded: ["exposure#0", "exposure#1"])
    #expect(f.id == "exposure#1")
    f.imageOpened(modules, expanded: ["sigmoid#0"])
    #expect(f.id == nil)
    f = ModuleFocus(id: "crop#0")
    f.imageOpened(modules, expanded: ["crop#0"])
    #expect(f.id == nil)
  }
}
