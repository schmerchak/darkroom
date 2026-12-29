import Testing
@testable import DarktableKit

struct ModuleCommandTests {
  private let exposure = ModuleCommand.Subject(title: "Exposure 2", module: "Exposure", canMultiInstance: true,
                                               canMoveUp: true, canMoveDown: true, instances: 2, atDefaults: false,
                                               favorite: false, hidden: false)

  // every command is in the menus once
  @Test func theGroupsHoldEveryCommandOnce() {
    let listed = ModuleCommand.groups.flatMap { $0 }
    #expect(listed.count == ModuleCommand.allCases.count)
    #expect(Set(listed) == Set(ModuleCommand.allCases))
  }

  // the menu bar names the module. the two that act on every instance
  // name the module, not the instance
  @Test func theMenuBarNamesTheModule() {
    let titles = ModuleCommand.allCases.map { $0.title(exposure, in: .menuBar) }
    #expect(titles == ["New Exposure 2 Instance", "Duplicate Exposure 2", "Rename Exposure 2…", "Move Exposure 2 Up",
                       "Move Exposure 2 Down", "Reset Exposure 2", "Delete Exposure 2", "Add Exposure to Favorites",
                       "Hide Exposure"])
  }

  @Test func theContextMenuLeavesTheNameOut() {
    let titles = ModuleCommand.allCases.map { $0.title(exposure, in: .context) }
    #expect(titles == ["New Instance", "Duplicate", "Rename…", "Move Up", "Move Down", "Reset", "Delete",
                       "Add to Favorites", "Hide Module"])
  }

  @Test func theTogglesSayWhatTheyWouldDo() {
    var s = exposure
    s.favorite = true
    s.hidden = true
    #expect(ModuleCommand.favorite.title(s, in: .menuBar) == "Remove Exposure from Favorites")
    #expect(ModuleCommand.hide.title(s, in: .menuBar) == "Show Exposure")
    #expect(ModuleCommand.favorite.title(s, in: .context) == "Remove from Favorites")
    #expect(ModuleCommand.hide.title(s, in: .context) == "Show Module")
  }

  // no module focused: named for modules in general, and grayed
  @Test func withoutAModuleEveryCommandIsGrayed() {
    for command in ModuleCommand.allCases {
      #expect(!command.isEnabled(nil))
      #expect(!command.title(nil, in: .menuBar).isEmpty)
    }
    #expect(ModuleCommand.newInstance.title(nil, in: .menuBar) == "New Instance")
    #expect(ModuleCommand.duplicate.title(nil, in: .menuBar) == "Duplicate Module")
  }

  // the context menu leaves it out, and a group with nothing left
  @Test func theContextMenuListsWhatApplies() {
    #expect(ModuleCommand.groups(for: exposure, in: .context) == ModuleCommand.groups)
    let single = ModuleCommand.Subject(title: "Demosaic", module: "Demosaic", canMultiInstance: false,
                                       canMoveUp: false, canMoveDown: false, instances: 1, atDefaults: true,
                                       favorite: false, hidden: false)
    #expect(ModuleCommand.groups(for: single, in: .context) == [[.rename], [.favorite, .hide]])
    for subject in [nil, single] { #expect(ModuleCommand.groups(for: subject, in: .menuBar) == ModuleCommand.groups) }
    #expect(ModuleCommand.groups(for: nil, in: .context).isEmpty)
  }

  @Test func whatDoesNotApplyIsGrayed() {
    #expect(ModuleCommand.allCases.allSatisfy { $0.isEnabled(exposure) })
    let single = ModuleCommand.Subject(title: "Demosaic", module: "Demosaic", canMultiInstance: false,
                                       canMoveUp: false, canMoveDown: false, instances: 1, atDefaults: true,
                                       favorite: false, hidden: false)
    #expect(ModuleCommand.allCases.filter { $0.isEnabled(single) } == [.rename, .favorite, .hide])
    // while an instance change is applied, only the preferences
    var busy = exposure
    busy.busy = true
    #expect(ModuleCommand.allCases.filter { $0.isEnabled(busy) } == [.favorite, .hide])
    // crop mode covers the modules: none
    var covered = exposure
    covered.covered = true
    #expect(ModuleCommand.allCases.filter { $0.isEnabled(covered) } == [])
  }
}
