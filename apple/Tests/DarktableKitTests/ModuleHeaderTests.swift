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

  // an open module's settings start where its name does, past the
  // switch and the gap after it; a disclosure inside indents one step more
  @Test func settingsStartAtTheName() {
    #expect(ModuleHeader.switchWidth == 16)
    #expect(ModuleHeader.settingsIndent == ModuleHeader.switchWidth + ModuleHeader.nameSpacing)
    #expect(ModuleHeader.settingsIndent == 22)
  }

  // each trailing control has a slot of its own, in a fixed order, so
  // none moves when another shows or hides: reset, then the disclosure on
  // the trailing edge, as a Mac sidebar has it. the instance menu has no
  // slot since F85: it is the header's context menu
  @Test func trailingSlotsAreFixed() {
    #expect(ModuleHeader.Slot.allCases == [.reset, .disclosure])
    #expect(ModuleHeader.slotWidth >= 20)
  }

  // the slots reach past the margin by the chevron's own inset in its
  // slot, so its ink, not its hover fill, meets the margin
  @Test func overhangIsTheChevronsInset() {
    #expect(ModuleHeader.trailingOverhang == (ModuleHeader.slotWidth - ModuleHeader.chevronIconWidth) / 2)
    #expect(ModuleHeader.trailingOverhang > 0 && ModuleHeader.trailingOverhang < ModuleHeader.slotWidth / 2)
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

struct ModuleHeaderResetTests {
  // the reset arrow shows as the chevron does, and only with something to
  // reset; hidden, its slot stays
  @Test func resetShowsOnHoverOrFocusWhenModified() {
    #expect(!ModuleHeader.resetShown(modified: true, rowHovered: false, focused: false))
    #expect(ModuleHeader.resetShown(modified: true, rowHovered: true, focused: false))
    #expect(ModuleHeader.resetShown(modified: true, rowHovered: false, focused: true))
    #expect(ModuleHeader.resetShown(modified: true, rowHovered: false, focused: false, highlighted: true))
    // nothing to reset: never shown
    #expect(!ModuleHeader.resetShown(modified: false, rowHovered: true, focused: true, highlighted: true))
  }

  // the modified dot is decorative; VoiceOver hears it in the name
  @Test func spokenNameSaysModified() {
    #expect(ModuleHeader.spokenName("Exposure", modified: true) == "Exposure, modified")
    #expect(ModuleHeader.spokenName("Exposure", modified: false) == "Exposure")
  }
}

struct ModuleHeaderNameClickTests {
  // F85: a click on a header's name opens or closes it, as its chevron
  // does, Option-click every module too; a Control-click is the context
  // menu's, so it toggles nothing
  @Test func aClickOnTheNameTogglesLikeTheChevron() {
    #expect(ModuleHeader.nameClick([]) == .toggle(all: false))
    #expect(ModuleHeader.nameClick([.option]) == .toggle(all: true))
    #expect(ModuleHeader.nameClick([.control]) == nil)
    #expect(ModuleHeader.nameClick([.control, .option]) == nil)
    // Command and Shift add nothing of their own
    #expect(ModuleHeader.nameClick([.command]) == .toggle(all: false))
  }
}

