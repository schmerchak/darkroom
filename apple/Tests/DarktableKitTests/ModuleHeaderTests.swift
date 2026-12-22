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
    #expect(ModuleHeader.Slot.allCases == [.disclosure, .reset, .more])
    #expect(ModuleHeader.slotWidth >= 20)
  }

  // at rest the chevron is hidden and reset often is: the outermost slot
  // holds the instance menu, always shown, so the header's last visible
  // icon lies on the trailing margin as the checkbox does on the leading
  @Test func outermostSlotIsAlwaysShown() {
    #expect(ModuleHeader.Slot.allCases.last == .more)
  }

  // the slots reach past the margin by the icon's own inset in its slot,
  // so its ink, not its hover fill, meets the margin
  @Test func overhangIsTheIconsInset() {
    #expect(ModuleHeader.trailingOverhang == (ModuleHeader.slotWidth - ModuleHeader.instanceIconWidth) / 2)
    #expect(ModuleHeader.trailingOverhang > 0 && ModuleHeader.trailingOverhang < 8)
  }
}

struct ModuleHeaderDisclosureTests {
  // shown while the row is hovered or the chevron has the keyboard focus,
  // as a Mac sidebar's section chevrons
  @Test func disclosureShowsOnHoverOrFocus() {
    #expect(!ModuleHeader.disclosureShown(rowHovered: false, focused: false))
    #expect(ModuleHeader.disclosureShown(rowHovered: true, focused: false))
    #expect(ModuleHeader.disclosureShown(rowHovered: false, focused: true))
    #expect(ModuleHeader.disclosureShown(rowHovered: true, focused: true))
    // pressed: the row's hover is not reported while a press is tracked
    #expect(ModuleHeader.disclosureShown(rowHovered: false, focused: false, highlighted: true))
  }
}
