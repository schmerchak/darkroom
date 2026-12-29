import Foundation
import Testing
@testable import DarktableKit

struct SidebarSectionTests {
  @Test func aSectionStaysAsItWasLeft() {
    let name = "SidebarSectionTests-\(UUID())", defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(SidebarSection.open(in: defaults) == Set(SidebarSection.allCases))
    SidebarSection.albums.save(open: false, to: defaults)
    SidebarSection.folders.save(open: false, to: defaults)
    #expect(SidebarSection.open(in: defaults) == Set(SidebarSection.allCases).subtracting([.albums, .folders]))
    SidebarSection.albums.save(open: true, to: defaults)
    #expect(SidebarSection.open(in: defaults) == Set(SidebarSection.allCases).subtracting([.folders]))
  }
}

struct TreeRowTests {
  func row(_ canOpen: Bool, _ isOpen: Bool, parent: String? = "parent", first: String? = nil) -> TreeRow<String> {
    TreeRow(canOpen: canOpen, isOpen: isOpen, parent: parent, first: first)
  }

  @Test func rightOpensAndThenGoesIn() {
    #expect(row(true, false).move(.right) == .open)
    // rows known from the last time it was open are not in sight
    #expect(row(true, false, first: "a").move(.right) == .open)
    #expect(row(true, true, first: "a").move(.right) == .choose("a"))
    // still being read, or it cannot be
    #expect(row(true, true).move(.right) == .stay)
    #expect(row(false, false).move(.right) == .stay && row(false, true).move(.right) == .stay)
  }

  @Test func leftClosesAndThenGoesOut() {
    #expect(row(true, true, first: "a").move(.left) == .close && row(true, true).move(.left) == .close)
    #expect(row(true, false).move(.left) == .choose("parent"))
    // open, with nothing in it: there is no triangle to close
    #expect(row(false, true).move(.left) == .choose("parent"))
    #expect(row(true, false, parent: nil).move(.left) == .stay)
  }
}
