import Foundation
import Testing
@testable import DarktableKit

struct ExportPresetsTests {
  private func defaults() throws -> UserDefaults {
    try #require(UserDefaults(suiteName: "export-presets-\(UUID().uuidString)"))
  }

  @Test func roundTrip() throws {
    let defaults = try defaults()
    #expect(ExportPresets.load(from: defaults) == ExportPresets())
    var presets = ExportPresets()
    var s = ExportSettings()
    s.format = "png"
    s.bitDepth = 16
    s.sizeMode = .percent
    s.percent = 30
    s.folder = "/tmp/presets"
    s.template = "$(FILE_NAME)-print"
    s.conflict = .overwrite
    let added = presets.add(name: "Print", settings: s)
    let print = try #require(added)
    let small = presets.add(name: "Small", settings: ExportSettings())
    let web = try #require(small)
    presets.lastUsedID = print.id
    presets.save(to: defaults)

    let loaded = ExportPresets.load(from: defaults)
    #expect(loaded == presets)
    #expect(loaded.user.map(\.name) == ["Print", "Small"])
    #expect(loaded.preset(print.id)?.settings == s)
    #expect(loaded.lastUsed?.id == print.id)
    #expect(loaded.all.map(\.id) == ExportPresets.builtIns.map(\.id) + [print.id, web.id])
    let stored = try #require(JSONValue.parse(String(decoding: loaded.json, as: UTF8.self))?.object)
    #expect(stored["version"] == .number(Double(ExportPresets.version)))
  }

  @Test func editedState() throws {
    var presets = ExportPresets()
    let web = try #require(presets.preset("builtin.web"))
    var s = web.settings
    #expect(web.matches(s))
    s.longEdge = 1600
    #expect(!web.matches(s))
    s.longEdge = web.settings.longEdge
    #expect(web.matches(s))
    s.includeLocation.toggle()
    #expect(!web.matches(s))

    // a built-in profile leaves an ICC file's name in place, which darktable ignores
    s = web.settings
    s.profileFilename = "some.icc"
    #expect(web.matches(s))
    s.profileType = ColorProfile.file
    #expect(!web.matches(s))

    // after Update the preset is clean again
    var edited = web.settings
    edited.quality = 70
    let added = presets.add(name: "Mine", settings: web.settings)
    let mine = try #require(added)
    #expect(!mine.matches(edited))
    let done1 = presets.update(mine.id, settings: edited)
    #expect(done1)
    #expect(try #require(presets.preset(mine.id)).matches(edited))
  }

  @Test func builtInsCannotBeChanged() throws {
    var presets = ExportPresets()
    for builtIn in ExportPresets.builtIns {
      #expect(builtIn.isBuiltIn)
      var s = builtIn.settings
      s.quality = 10
      let done2 = presets.update(builtIn.id, settings: s)
      #expect(!done2)
      let done3 = presets.rename(builtIn.id, to: "Other")
      #expect(!done3)
      let done4 = presets.delete(builtIn.id)
      #expect(!done4)
    }
    #expect(presets.all == ExportPresets.builtIns)
    #expect(ExportPresets.builtIns.map(\.name) == ["Full Size JPEG", "Web", "Archive TIFF"])

    // duplicated: a user preset of the same settings, which can change
    let web = try #require(presets.preset("builtin.web"))
    #expect(presets.copyName(of: web.name) == "Web Copy")
    let copyName = presets.copyName(of: web.name)
    let added = presets.add(name: copyName, settings: web.settings)
    let copy = try #require(added)
    #expect(!copy.isBuiltIn && copy.matches(web.settings))
    #expect(presets.copyName(of: web.name) == "Web Copy 2")
    let done5 = presets.rename(copy.id, to: "Blog")
    #expect(done5)
    let done6 = presets.delete(copy.id)
    #expect(done6)

    // a stored preset claiming a built-in's id does not replace it
    let forged = ExportPresets(user: [ExportPreset(id: "builtin.web", name: "Web", settings: ExportSettings())])
    #expect(ExportPresets(json: forged.json).all == ExportPresets.builtIns)
  }

  @Test func names() {
    var presets = ExportPresets()
    #expect(presets.problem(naming: "  ") == .empty)
    #expect(presets.problem(naming: "web") == .taken)
    let refused = presets.add(name: "Web", settings: ExportSettings())
    #expect(refused == nil)
    let mine = presets.add(name: " Mine ", settings: ExportSettings())
    #expect(mine?.name == "Mine")
    #expect(presets.problem(naming: "mine") == .taken)
    #expect(presets.problem(naming: "Mine", except: mine?.id) == nil)
    let done7 = presets.rename(mine!.id, to: "Archive TIFF")
    #expect(!done7)
  }

  // a preset stored by an older build lacks later settings: they take
  // their defaults. one that cannot be read is dropped, not the rest
  @Test func olderPresetsMigrate() throws {
    let old = #"""
      {"version":1,"lastUsed":"a",
       "presets":[
         {"id":"a","name":"Old","settings":{"format":"png","quality":80,"folder":"/old"}},
         {"id":"b","name":"Broken","settings":"not settings"},
         {"id":"c","name":"Newer","settings":{"format":"webp","someLaterSetting":3},"someLaterField":true}
       ]}
      """#
    let presets = ExportPresets(json: Data(old.utf8))
    #expect(presets.user.map(\.name) == ["Old", "Newer"])
    let a = try #require(presets.preset("a"))
    #expect(a.settings.format == "png" && a.settings.quality == 80 && a.settings.folder == "/old")
    #expect(a.settings.template == ExportSettings().template)
    #expect(a.settings.conflict == ExportSettings().conflict)
    #expect(a.settings.sizeMode == .original)
    #expect(presets.lastUsed?.name == "Old")
    #expect(presets.preset("c")?.settings.format == "webp")

    // unreadable storage is no presets, not a failure
    #expect(ExportPresets(json: Data("[]".utf8)) == ExportPresets())
  }

  @Test func formatsThisBuildLacks() {
    let jpeg = ExportFormat(name: "jpeg", label: "JPEG", extension: "jpg",
                            quality: .init(min: 5, max: 100, default: 95),
                            depths: [.init(bits: 8, float: false)], depth: 8)
    var s = ExportSettings()
    s.format = "webp"
    let webp = ExportPreset(name: "WebP", settings: s)
    #expect(webp.unavailableReason(formats: [jpeg]) != nil)
    #expect(ExportPresets.builtIns[0].unavailableReason(formats: [jpeg]) == nil)
    // formats not read yet: nothing is ruled out
    #expect(webp.unavailableReason(formats: []) == nil)
  }
}
