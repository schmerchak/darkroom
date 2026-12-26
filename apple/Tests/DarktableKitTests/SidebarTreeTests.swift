import Foundation
import Testing
@testable import DarktableKit

struct SidebarSectionTests {
  @Test func aSectionStaysAsItWasLeft() {
    let name = "SidebarSectionTests-\(UUID())", defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(SidebarSection.open(in: defaults) == Set(SidebarSection.allCases))
    SidebarSection.albums.save(open: false, to: defaults)
    SidebarSection.mac.save(open: false, to: defaults)
    #expect(SidebarSection.open(in: defaults) == [.library, .folders])
    SidebarSection.albums.save(open: true, to: defaults)
    #expect(SidebarSection.open(in: defaults) == [.library, .albums, .folders])
  }
}
