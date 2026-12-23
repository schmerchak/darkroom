import Foundation
import Testing
@testable import DarktableKit

struct HiddenModulesTests {
  // a hidden module leaves the list while it is off
  @Test func aHiddenModuleThatIsOffIsNotListed() {
    #expect(!HiddenModules.listed(hidden: true, enabled: false, pinned: false, showHidden: false))
    #expect(HiddenModules.listed(hidden: false, enabled: false, pinned: false, showHidden: false))
  }

  // hiding never hides an edit that changes the image: a module that is
  // on stays listed
  @Test func aHiddenModuleThatIsOnStaysListed() {
    #expect(HiddenModules.listed(hidden: true, enabled: true, pinned: false, showHidden: false))
  }

  // opened from the search, it shows until another image opens
  @Test func aHiddenModuleOpenedFromTheSearchIsListed() {
    #expect(HiddenModules.listed(hidden: true, enabled: false, pinned: true, showHidden: false))
  }

  // View > Show Hidden Modules brings them back where they would be
  @Test func showHiddenModulesListsThemWhereTheyWouldBe() {
    #expect(HiddenModules.listed(hidden: true, enabled: false, pinned: false, showHidden: true))
  }

  // the set is kept per user, by op, across launches
  @Test func theSetPersists() throws {
    let suite = "HiddenModulesTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(HiddenModules.load(from: defaults) == [])
    HiddenModules.save(["exposure", "sigmoid"], to: defaults)
    #expect(HiddenModules.load(from: defaults) == ["exposure", "sigmoid"])
    HiddenModules.save([], to: defaults)
    #expect(HiddenModules.load(from: defaults) == [])
  }

  // the search finds a hidden module, and its settings, marked hidden;
  // a setting's own reason wins, and hidden lines come after shown ones
  @Test func searchMarksHiddenModules() {
    let entries = [
      InspectorSearch.Entry(id: "a#0", name: "Alpha exposure", settings: [], hidden: HiddenModules.reason),
      InspectorSearch.Entry(id: "b#0", name: "Beta exposure", settings: []),
      InspectorSearch.Entry(id: "c#0", name: "Gamma", settings: [
        InspectorSearch.Setting(name: "x", label: "Exposure x"),
        InspectorSearch.Setting(name: "y", label: "Exposure y", hidden: "Applies with z."),
      ], hidden: HiddenModules.reason),
    ]
    let r = InspectorSearch.results("exposure", in: entries)
    #expect(r.map(\.id) == ["b#0/", "a#0/", "c#0/x", "c#0/y"])
    #expect(r.map(\.reason) == [nil, HiddenModules.reason, HiddenModules.reason, "Applies with z."])
  }
}
