import Testing
@testable import DarktableKit

@Suite(.serialized) @MainActor
struct ProfileTests {
  @Test func outputProfilesAreDarktablesExportList() throws {
    let profiles = Fixture.engine.outputProfiles()
    let srgb = try #require(profiles.first { $0.type == ColorProfile.srgb })
    #expect(!srgb.name.isEmpty && srgb.filename.isEmpty)
    #expect(profiles.contains { $0.type == 2 })   // Adobe RGB
    #expect(!profiles.contains { $0.type == 8 })  // the display: not for export
    #expect(Set(profiles).count == profiles.count)
  }

  @Test func coloroutDescribesItsFileName() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    let colorout = try #require(s.modules().first { $0.op == "colorout" })
    let file = try #require(colorout.textFields.first { $0.name == "filename" })
    #expect(file.value == "" && file.defaultValue == "")
    // an export profile is two fields, neither a number with a menu of its own
    #expect(colorout.fields.contains { $0.name == "type" })
  }

  @Test func textIsQueuedReadBackAndApplied() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 200, height: 150)
    let before = s.generation
    #expect(s.setText(op: "colorout", field: "filename", value: "custom.icc"))
    #expect(s.generation > before)
    #expect(s.text(op: "colorout", field: "filename") == "custom.icc")
    _ = try #require(s.render())
    #expect(s.text(op: "colorout", field: "filename") == "custom.icc")
    let colorout = try #require(s.modules().first { $0.op == "colorout" })
    #expect(colorout.textFields.first { $0.name == "filename" }?.value == "custom.icc")
  }

  @Test func textMustFitATextField() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    #expect(!s.setText(op: "colorout", field: "type", value: "1"))
    #expect(!s.setText(op: "colorout", field: "nonexistent", value: ""))
    // the field holds 512 bytes, its terminator included
    #expect(!s.setText(op: "colorout", field: "filename", value: String(repeating: "a", count: 512)))
    #expect(s.setText(op: "colorout", field: "filename", value: String(repeating: "a", count: 511)))
  }

  @Test func aProfileIsFoundByTypeAndForFilesByName() {
    let srgb = ColorProfile(type: ColorProfile.srgb, filename: "", name: "sRGB")
    let file = ColorProfile(type: ColorProfile.file, filename: "a.icc", name: "A")
    let other = ColorProfile(type: ColorProfile.file, filename: "b.icc", name: "B")
    let all = [srgb, file, other]
    // a built-in profile ignores the file name left from an earlier choice
    #expect(ColorProfile.selected(in: all, type: ColorProfile.srgb, filename: "a.icc") == srgb)
    #expect(ColorProfile.selected(in: all, type: ColorProfile.file, filename: "b.icc") == other)
    #expect(ColorProfile.selected(in: all, type: ColorProfile.file, filename: "gone.icc") == nil)
  }
}
