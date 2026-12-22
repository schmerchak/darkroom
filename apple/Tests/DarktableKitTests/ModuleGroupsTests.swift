import Foundation
import Testing
@testable import DarktableKit

struct ModuleGroupsTests {
  typealias Item = ModuleGroups.Item

  // in list order, the last applied first, as the inspector lists them
  static let items = [
    Item(id: "colorout#0", op: "colorout", enabled: true, canDisable: false),
    Item(id: "bilat#0", op: "bilat", enabled: false, canDisable: true),
    Item(id: "sigmoid#0", op: "sigmoid", enabled: true, canDisable: true),
    Item(id: "exposure#1", op: "exposure", enabled: true, canDisable: true),
    Item(id: "vignette#0", op: "vignette", enabled: false, canDisable: true),
    Item(id: "exposure#0", op: "exposure", enabled: false, canDisable: true),
    Item(id: "colorin#0", op: "colorin", enabled: true, canDisable: false),
    Item(id: "highlights#0", op: "highlights", enabled: true, canDisable: true),
    Item(id: "demosaic#0", op: "demosaic", enabled: true, canDisable: false),
    Item(id: "rawdenoise#0", op: "rawdenoise", enabled: false, canDisable: false),
  ]

  // favorites first in the user's order, every instance of one together
  // in its slot and listed even when off; the rest in pipe order; the
  // modules without a switch in the pipeline group
  @Test func activeView() {
    let g = ModuleGroups.partition(Self.items, favorites: ["exposure", "bilat"], showAll: false, showHiddenModules: false)
    #expect(g.favorites == ["exposure#1", "exposure#0", "bilat#0"])
    #expect(g.rest == ["sigmoid#0", "highlights#0"])
    #expect(g.pipeline == ["colorout#0", "colorin#0", "demosaic#0"])
  }

  // All adds what is off. a module without a switch that is off does not
  // apply to the image (rawdenoise on a non-raw): it stays where it was,
  // in the rest, not with the always-on ones
  @Test func allView() {
    let g = ModuleGroups.partition(Self.items, favorites: ["exposure", "bilat"], showAll: true, showHiddenModules: false)
    #expect(g.favorites == ["exposure#1", "exposure#0", "bilat#0"])
    #expect(g.rest == ["sigmoid#0", "vignette#0", "highlights#0", "rawdenoise#0"])
    #expect(g.pipeline == ["colorout#0", "colorin#0", "demosaic#0"])
  }

  // a favorite the image does not have takes no place
  @Test func favoritesTheImageLacksAreSkipped() {
    let g = ModuleGroups.partition(Self.items, favorites: ["channelmixerrgb", "sigmoid"], showAll: false, showHiddenModules: false)
    #expect(g.favorites == ["sigmoid#0"])
    #expect(!g.rest.contains("sigmoid#0"))
  }

  // the user's choice wins: an always-on module made a favorite is listed
  // there, not in the pipeline group
  @Test func aFavoriteWithoutASwitchIsAFavorite() {
    let g = ModuleGroups.partition(Self.items, favorites: ["colorin"], showAll: false, showHiddenModules: false)
    #expect(g.favorites == ["colorin#0"])
    #expect(g.pipeline == ["colorout#0", "demosaic#0"])
  }

  // hidden modules follow HiddenModules.listed in the rest
  @Test func hiddenModulesInTheRest() {
    var items = Self.items
    items[4].hidden = true // vignette, off
    items[2].hidden = true // sigmoid, on
    let all = ModuleGroups.partition(items, favorites: [], showAll: true, showHiddenModules: false)
    #expect(!all.rest.contains("vignette#0"))
    #expect(all.rest.contains("sigmoid#0"))
    let shown = ModuleGroups.partition(items, favorites: [], showAll: true, showHiddenModules: true)
    #expect(shown.rest.contains("vignette#0"))
  }

  // a module switched off in the Active view stays in place, and one
  // opened from the search is listed while off
  @Test func lingeringAndPinnedStayInActive() {
    var items = Self.items
    items[4].lingering = true // vignette
    items[1].pinned = true // bilat, not a favorite here
    let g = ModuleGroups.partition(items, favorites: [], showAll: false, showHiddenModules: false)
    #expect(g.rest == ["bilat#0", "sigmoid#0", "exposure#1", "vignette#0", "highlights#0"])
  }

  @Test func ordered() {
    let g = ModuleGroups.Groups(favorites: ["a"], rest: ["b"], pipeline: ["c"])
    #expect(g.ordered(pipelineOpen: true) == ["a", "b", "c"])
    #expect(g.ordered(pipelineOpen: false) == ["a", "b"])
    // a closed Favorites or Modules group lists none of its modules either
    #expect(g.ordered(favoritesOpen: false, pipelineOpen: true) == ["b", "c"])
    #expect(g.ordered(restOpen: false, pipelineOpen: false) == ["a"])
    #expect(g.group(of: "c") == .pipeline)
    #expect(g.group(of: "a") == .favorites)
    #expect(g.group(of: "z") == nil)
  }

  // the pipeline group opens itself while one of its modules is modified
  @Test func pipelineModified() {
    var items = Self.items
    #expect(!ModuleGroups.pipelineModified(items, favorites: []))
    items[2].modified = true // sigmoid: not in the group
    #expect(!ModuleGroups.pipelineModified(items, favorites: []))
    items[6].modified = true // colorin
    #expect(ModuleGroups.pipelineModified(items, favorites: []))
    #expect(!ModuleGroups.pipelineModified(items, favorites: ["colorin"]))
  }
}

struct LingeringTests {
  // switched off in Active it stays; switching it on again keeps it in
  // place; switching the view or opening another image lets it go
  @Test func offStaysUntilTheViewChanges() {
    var l = ModuleGroups.Lingering()
    l.switched("vignette#0", on: false, showAll: false)
    #expect(l.ids == ["vignette#0"])
    l.switched("vignette#0", on: true, showAll: false)
    #expect(l.ids == ["vignette#0"])
    l.reset()
    #expect(l.ids.isEmpty)
  }

  // in All nothing leaves the list, so nothing lingers
  @Test func allKeepsNothing() {
    var l = ModuleGroups.Lingering()
    l.switched("vignette#0", on: false, showAll: true)
    #expect(l.ids.isEmpty)
  }
}

struct FavoritesTests {
  static func defaults() throws -> (UserDefaults, String) {
    let suite = "FavoritesTests.\(UUID().uuidString)"
    return (try #require(UserDefaults(suiteName: suite)), suite)
  }

  // a new user starts with the starter set; once written, even empty,
  // the user's own list is kept
  @Test func starterSetOnlyOnFirstRun() throws {
    let (defaults, suite) = try Self.defaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(Favorites.load(from: defaults, usedBefore: false) == Favorites.starter)
    // kept from the first run on, so a later starter set changes nobody's
    #expect(defaults.stringArray(forKey: Favorites.key) == Favorites.starter)
    #expect(Favorites.load(from: defaults, usedBefore: true) == Favorites.starter)
    Favorites.save([], to: defaults)
    #expect(Favorites.load(from: defaults, usedBefore: false) == [])
    Favorites.save(["bilat", "exposure"], to: defaults)
    #expect(Favorites.load(from: defaults, usedBefore: false) == ["bilat", "exposure"])
  }

  // the scene-referred default workflow (sigmoid) and local contrast.
  // exposure, white balance and color balance rgb left it when the Adjust
  // panel took them over (design-adjust.md, decision 3)
  @Test func starterSet() {
    #expect(Favorites.starter == ["channelmixerrgb", "sigmoid", "bilat"])
    #expect(Favorites.earlierStarter
            == ["exposure", "temperature", "channelmixerrgb", "sigmoid", "colorbalancergb", "bilat"])
  }

  // someone who used the app before the change, and never changed their
  // favorites, keeps the set they had: the change is for new users only
  @Test func anEarlierUserKeepsTheEarlierStarterSet() throws {
    let (defaults, suite) = try Self.defaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(Favorites.load(from: defaults, usedBefore: true) == Favorites.earlierStarter)
    #expect(Favorites.load(from: defaults, usedBefore: false) == Favorites.earlierStarter)
    Favorites.save(["bilat"], to: defaults)
    #expect(Favorites.load(from: defaults, usedBefore: true) == ["bilat"])
  }

  // whether the app ran before: anything in its defaults
  @Test func usedBeforeIsAnythingInTheDefaults() throws {
    let (defaults, suite) = try Self.defaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(!Favorites.usedBefore(defaults.persistentDomain(forName: suite)))
    defaults.set(true, forKey: "showInspector")
    #expect(Favorites.usedBefore(defaults.persistentDomain(forName: suite)))
  }

  @Test func addAndRemove() {
    #expect(Favorites.adding("vignette", to: ["exposure"]) == ["exposure", "vignette"])
    #expect(Favorites.adding("exposure", to: ["exposure"]) == ["exposure"])
    #expect(Favorites.removing("exposure", from: ["exposure", "bilat"]) == ["bilat"])
  }

  // a drag among the listed favorites' rows, as List.onMove reports it.
  // instances move with their op; favorites the image lacks keep their place
  @Test func reorder() {
    let favorites = ["exposure", "temperature", "sigmoid", "bilat"]
    // rows: exposure#1, exposure#0, sigmoid, bilat (no temperature in the image)
    let rows = ["exposure", "exposure", "sigmoid", "bilat"]
    // bilat to the top
    #expect(Favorites.moving(favorites, rows: rows, from: [3], to: 0) == ["bilat", "temperature", "exposure", "sigmoid"])
    // exposure#0 below sigmoid: exposure is where its first instance lands
    #expect(Favorites.moving(favorites, rows: rows, from: [0], to: 3) == ["exposure", "temperature", "sigmoid", "bilat"])
    #expect(Favorites.moving(favorites, rows: rows, from: [0, 1], to: 3) == ["sigmoid", "temperature", "exposure", "bilat"])
    // sigmoid to the end
    #expect(Favorites.moving(favorites, rows: rows, from: [2], to: 4) == ["exposure", "temperature", "bilat", "sigmoid"])
  }

  // a move by name, as the automation channel and VoiceOver do it
  @Test func moveOpToIndex() {
    let favorites = ["exposure", "temperature", "sigmoid"]
    #expect(Favorites.moving("sigmoid", to: 0, in: favorites) == ["sigmoid", "exposure", "temperature"])
    #expect(Favorites.moving("exposure", to: 9, in: favorites) == ["temperature", "sigmoid", "exposure"])
    #expect(Favorites.moving("vignette", to: 0, in: favorites) == favorites)
  }
}

struct PipelineSectionTests {
  // closed by default; the user's choice is remembered; it opens itself
  // while one of its modules is modified
  @Test func openState() {
    #expect(!PipelineSection.isOpen(stored: false, modified: false, override: nil))
    #expect(PipelineSection.isOpen(stored: true, modified: false, override: nil))
    #expect(PipelineSection.isOpen(stored: false, modified: true, override: nil))
    #expect(!PipelineSection.isOpen(stored: false, modified: true, override: false))
  }

  // closing it while it opened itself holds for this image only; with
  // nothing modified the choice is stored
  @Test func toggling() {
    let closed = PipelineSection.toggled(open: false, stored: false, modified: true)
    #expect(closed.stored == false && closed.override == false)
    let opened = PipelineSection.toggled(open: true, stored: false, modified: false)
    #expect(opened.stored == true && opened.override == nil)
    let shut = PipelineSection.toggled(open: false, stored: true, modified: false)
    #expect(shut.stored == false && shut.override == nil)
  }

  @Test func storedDefaultsToClosed() throws {
    let suite = "PipelineSectionTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(defaults.bool(forKey: PipelineSection.key) == false)
  }
}

struct GroupSectionTests {
  // Favorites and Modules are open until the user closes one, and stay
  // as the user left them, each under its own key
  @Test func openUntilClosed() throws {
    let suite = "GroupSectionTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(GroupSection.load(.favorites, from: defaults) == true)
    #expect(GroupSection.load(.rest, from: defaults) == true)
    GroupSection.save(.rest, open: false, to: defaults)
    #expect(GroupSection.load(.rest, from: defaults) == false)
    #expect(GroupSection.load(.favorites, from: defaults) == true)
    #expect(GroupSection.key(.favorites) != GroupSection.key(.rest))
    #expect(GroupSection.key(.favorites) != PipelineSection.key && GroupSection.key(.rest) != PipelineSection.key)
  }

  // a search result in a closed group opens it for this image only
  @Test func revealOpensForTheImage() {
    #expect(!GroupSection.isOpen(stored: false, override: nil))
    #expect(GroupSection.isOpen(stored: false, override: true))
    #expect(GroupSection.isOpen(stored: true, override: nil))
  }

  // the group a search result's module is listed in: a favorite wins over
  // the pipeline group, as ModuleGroups.partition decides
  @Test func groupOfAModule() {
    #expect(ModuleGroups.group(op: "exposure", enabled: true, canDisable: true, favorites: ["exposure"]) == .favorites)
    #expect(ModuleGroups.group(op: "colorin", enabled: true, canDisable: false, favorites: ["colorin"]) == .favorites)
    #expect(ModuleGroups.group(op: "colorin", enabled: true, canDisable: false, favorites: []) == .pipeline)
    #expect(ModuleGroups.group(op: "rawdenoise", enabled: false, canDisable: false, favorites: []) == .rest)
    #expect(ModuleGroups.group(op: "vignette", enabled: false, canDisable: true, favorites: []) == .rest)
  }
}
