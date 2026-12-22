import Foundation
import Testing
@testable import DarktableKit

struct ChromeVisibilityTests {
  @Test func everythingShowsByDefault() {
    let c = ChromeVisibility()
    #expect(c.inspectorPresented && c.toolbarShown && c.overlaysShown)
    #expect(c.inspectorTitle == "Hide Inspector")
    #expect(c.allTitle == "Hide Interface")
  }

  @Test func theInspectorToggles() {
    var c = ChromeVisibility()
    c.toggleInspector()
    #expect(!c.inspectorPresented && c.toolbarShown)
    #expect(c.inspectorTitle == "Show Inspector")
    c.toggleInspector()
    #expect(c.inspectorPresented)
  }

  // the image alone: no toolbar, inspector or overlays; the inspector's
  // preference is kept for when it all comes back
  @Test func hidingAllKeepsTheInspectorsPreference() {
    var c = ChromeVisibility()
    c.toggleAll()
    #expect(!c.inspectorPresented && !c.toolbarShown && !c.overlaysShown)
    #expect(c.inspectorShown)
    #expect(c.allTitle == "Show Interface")
    #expect(c.inspectorTitle == "Show Inspector")
    c.toggleAll()
    #expect(c.inspectorPresented && c.toolbarShown && c.overlaysShown)

    var closed = ChromeVisibility(inspectorShown: false)
    closed.toggleAll()
    closed.toggleAll()
    #expect(!closed.inspectorPresented && closed.toolbarShown)
  }

  // Esc brings everything back, and only then takes the key
  @Test func escapeShowsAllOnlyWhenHidden() {
    var c = ChromeVisibility()
    let ignored = c.escape()
    #expect(!ignored)
    #expect(c.inspectorPresented)
    c.toggleAll()
    let taken = c.escape()
    #expect(taken)
    #expect(c.toolbarShown && c.inspectorPresented && !c.allHidden)
  }

  @Test func showInspectorWhileAllHiddenShowsEverything() {
    var c = ChromeVisibility(inspectorShown: false)
    c.toggleAll()
    c.toggleInspector()
    #expect(!c.allHidden && c.inspectorPresented && c.toolbarShown)
  }

  // Edit > Find while everything is hidden: the search field is in the
  // inspector
  @Test func revealingTheInspectorShowsAll() {
    var c = ChromeVisibility()
    c.toggleAll()
    c.revealInspector()
    #expect(!c.allHidden && c.inspectorPresented)
  }

  // the inspector's visibility is remembered across launches; hiding all
  // is not
  @Test func onlyTheInspectorIsSaved() throws {
    let suite = "ChromeVisibilityTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(ChromeVisibility.load(from: defaults).inspectorShown)
    var c = ChromeVisibility()
    c.toggleInspector()
    c.toggleAll()
    c.save(to: defaults)
    let loaded = ChromeVisibility.load(from: defaults)
    #expect(!loaded.inspectorShown)
    #expect(!loaded.allHidden)
  }
}
