import Foundation
import Testing
@testable import DarktableKit

struct ChromeVisibilityTests {
  typealias Mode = InspectorMode

  /// a launch that leaves `panel` as the last mode but crop, with `mode`
  /// switched on
  private func chrome(_ mode: Mode?, panel: Mode = .adjust, hidden: Bool = false) -> ChromeVisibility {
    var c = ChromeVisibility(panel: panel)
    if let mode { c.press(mode) }
    if hidden { c.toggleAll() }
    return c
  }

  // just the photo, with the toolbar over it
  @Test func aLaunchIsPreview() {
    let c = ChromeVisibility()
    #expect(c.mode == nil && !c.inspectorPresented)
    #expect(c.toolbarShown && c.overlaysShown)
    #expect(c.inspectorTitle == "Show Inspector")
    #expect(c.allTitle == "Hide Interface")
  }

  // the grid is left for the photo as it was before, with its own surroundings
  @Test(arguments: [nil] + Mode.allCases, [false, true]) func theGridAndBack(mode: Mode?, hidden: Bool) {
    var c = chrome(mode, hidden: hidden)
    if mode == .crop { c = chrome(.info); c.press(.crop); if hidden { c.toggleAll() } }
    var was = c
    was.endCrop()
    c.showGrid()
    #expect(c.grid && c.shownMode == nil && !c.inspectorPresented && !c.filmstripShown && c.sidebarPresented && c.barShown)
    #expect(!c.interfaceHidden && c.toolbarShown && c.allTitle == "Hide Interface")
    var none = c
    #expect(!none.escape() && none == c)
    c.setSidebar(false)
    c.setSidebar(true)
    c.showPhoto()
    #expect(c == was)
  }

  // the key of the mode the photo was left in too: on, not off
  @Test(arguments: [nil] + Mode.allCases, Mode.allCases) func aModesKeyInTheGrid(from: Mode?, to: Mode) {
    var c = chrome(from)
    c.showGrid()
    c.press(to)
    #expect(!c.grid && c.mode == to && c.inspectorPresented)
  }

  @Test func theGridsPhotoAlone() {
    var c = ChromeVisibility(grid: true)
    c.toggleAll()
    #expect(!c.grid && c.interfaceHidden)
    c.toggleAll()
    #expect(!c.grid && !c.interfaceHidden)
  }

  // the group's order in the toolbar and the View menu
  @Test func theModesAreInOrder() {
    #expect(Mode.allCases == [.adjust, .crop, .modules, .info])
    #expect(Mode.allCases.map(\.title) == ["Adjust", "Crop", "Modules", "Info"])
    #expect(Mode.allCases.map(\.key) == ["e", "r", "m", "i"])
  }

  // a mode's button: on from anywhere, and off to Preview when it is on
  @Test(arguments: [nil] + Mode.allCases, Mode.allCases)
  func aModesButton(from: Mode?, to: Mode) {
    var c = chrome(from)
    c.press(to)
    #expect(c.mode == (from == to ? nil : to))
    #expect(c.inspectorPresented == (from != to))
    // sliding out, the inspector keeps the pane it had
    #expect(c.pane == to)
  }

  // Done and Cancel go back to where crop was entered from
  @Test(arguments: [nil, Mode.adjust, .modules, .info])
  func leavingCropGoesBack(from: Mode?) {
    var c = chrome(from)
    c.press(.crop)
    #expect(c.mode == .crop && c.pane == .crop)
    c.endCrop()
    #expect(c.mode == from)
    #expect(c.pane == from ?? .crop)
    // outside crop mode there is nothing to end
    let before = c
    c.endCrop()
    #expect(c == before)
  }

  // crop entered, left for a mode and entered again goes back to that one
  @Test func theWayBackIsTheLastEntrys() {
    var c = chrome(.adjust)
    c.press(.crop)
    c.press(.modules)
    c.press(.crop)
    c.endCrop()
    #expect(c.mode == .modules)
  }

  // ⌥⌘I: between Preview and the last mode but crop
  @Test func theInspectorTogglesTheLastPanel() {
    var c = chrome(.modules)
    c.toggleInspector()
    #expect(c.mode == nil && c.inspectorTitle == "Show Inspector")
    c.toggleInspector()
    #expect(c.mode == .modules && c.inspectorTitle == "Hide Inspector")
    // crop is never the last: it is left, and Modules comes back
    c.press(.crop)
    c.toggleInspector()
    #expect(c.mode == nil)
    c.toggleInspector()
    #expect(c.mode == .modules)
    // a first time gives Adjust
    var first = ChromeVisibility()
    first.toggleInspector()
    #expect(first.mode == .adjust)
  }

  // its edge dragged closed is Preview, whatever the mode was
  @Test(arguments: Mode.allCases)
  func draggedClosedIsPreview(mode: Mode) {
    var c = chrome(mode, panel: .modules)
    c.setInspector(false)
    #expect(c.mode == nil && c.pane == mode)
    c.setInspector(true)
    #expect(c.mode == (mode == .crop ? .modules : mode))
  }

  // the image alone, on top of any mode, which comes back with the rest
  @Test(arguments: [nil] + Mode.allCases)
  func hidingAllKeepsTheMode(mode: Mode?) {
    var c = chrome(mode, hidden: true)
    #expect(!c.inspectorPresented && !c.toolbarShown && !c.overlaysShown)
    #expect(c.mode == mode)
    #expect(c.allTitle == "Show Interface" && c.inspectorTitle == "Show Inspector")
    c.toggleAll()
    #expect(c == chrome(mode))
  }

  // Esc brings everything back, and only then takes the key
  @Test func escapeShowsAllOnlyWhenHidden() {
    var c = chrome(.adjust)
    let ignored = c.escape()
    #expect(!ignored)
    c.toggleAll()
    let taken = c.escape()
    #expect(taken)
    #expect(c.toolbarShown && c.inspectorPresented && !c.allHidden)
  }

  // Show Inspector with everything hidden shows everything, in the mode
  // that was on or the last one
  @Test func showInspectorWhileAllHiddenShowsEverything() {
    for (mode, then) in [(nil, Mode.modules), (.adjust, .adjust), (.crop, .crop)] as [(Mode?, Mode)] {
      var c = chrome(mode, panel: .modules, hidden: true)
      c.toggleInspector()
      #expect(!c.allHidden && c.mode == then)
    }
  }

  // a mode's key with everything hidden shows it, the one that is on too:
  // nothing said that it was on
  @Test func aModesKeyWhileAllHiddenShowsIt() {
    for mode in [nil] + Mode.allCases.map({ $0 }) {
      for key in Mode.allCases where !(mode == .crop && key == .crop) {
        var c = chrome(mode, hidden: true)
        c.press(key)
        #expect(!c.allHidden && c.mode == key)
      }
    }
    // the crop's box does say so: R ends it, and the image stays alone
    var c = chrome(.crop, hidden: true)
    c.press(.crop)
    #expect(c.allHidden && c.mode == nil)
  }

  // Edit > Find: the search field is in Modules alone, whatever was on or
  // last on
  @Test(arguments: [nil] + Mode.allCases, [false, true])
  func findOpensModules(from: Mode?, hidden: Bool) {
    var c = chrome(from, hidden: hidden)
    c.revealSearch()
    #expect(!c.allHidden && c.mode == .modules && c.pane == .modules && c.panel == .modules)
  }

  @Test func theBarIsThereButInCropAndWithEverythingHidden() {
    var c = chrome(nil)
    #expect(c.barShown)
    for mode in Mode.allCases {
      c.reveal(mode)
      #expect(c.barShown == (mode != .crop))
    }
    c.endCrop()
    c.toggleAll()
    #expect(!c.barShown)
  }

  // a search result opens the mode that holds it
  @Test func aResultOpensItsMode() {
    #expect(Mode.holding(module: "adjust.light", setting: nil) == .adjust)
    #expect(Mode.holding(module: "adjust.light", setting: "exposure") == .adjust)
    #expect(Mode.holding(module: "exposure#0", setting: "exposure") == .modules)
    var c = chrome(.adjust)
    c.reveal(.modules)
    #expect(c.mode == .modules)
    c.reveal(.modules)
    #expect(c.mode == .modules)
  }

  // the last mode but crop is remembered, never that it was on or that
  // all was hidden; what earlier versions stored goes
  @Test func onlyTheLastPanelIsSaved() throws {
    let suite = "ChromeVisibilityTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "showInspector")
    #expect(ChromeVisibility.load(from: defaults) == ChromeVisibility())
    var c = chrome(.modules)
    c.press(.crop)
    c.toggleAll()
    c.save(to: defaults)
    #expect(defaults.object(forKey: "showInspector") == nil)
    #expect(ChromeVisibility.load(from: defaults) == ChromeVisibility(panel: .modules))
    c.press(.info)
    c.save(to: defaults)
    #expect(ChromeVisibility.load(from: defaults) == ChromeVisibility(panel: .info))
    // crop or nonsense stored is Adjust
    for stored in ["crop", "x"] {
      defaults.set(stored, forKey: ChromeVisibility.panelKey)
      #expect(ChromeVisibility.load(from: defaults) == ChromeVisibility())
    }
  }

  // in every mode as they were left; hidden with everything else, and back
  @Test func theSidebarAndTheFilmstrip() {
    var c = ChromeVisibility()
    #expect(c.sidebarPresented && c.filmstripShown)
    for mode in Mode.allCases {
      c.press(mode)
      #expect(c.sidebarPresented && c.filmstripShown)
    }
    c.toggleAll()
    #expect(!c.sidebarPresented && !c.filmstripShown && c.sidebarTitle == "Show Sidebar")
    c.toggleAll()
    #expect(c.sidebarPresented && c.filmstripShown && c.filmstripTitle == "Hide Filmstrip")
    c.toggleAll()
    c.setSidebar(true)
    #expect(!c.allHidden && c.filmstripShown)
  }

  @Test func theyAreKeptOverALaunch() {
    let defaults = UserDefaults(suiteName: "chrome-\(UUID().uuidString)")!
    var c = ChromeVisibility.load(from: defaults)
    c.setSidebar(false)
    // hidden with the interface is not closed
    c.toggleAll()
    c.save(to: defaults)
    c = .load(from: defaults)
    #expect(!c.sidebar && c.filmstrip && c.filmstripShown)
  }
}
