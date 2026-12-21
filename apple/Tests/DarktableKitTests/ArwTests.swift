import Foundation
import Testing
@testable import DarktableKit

/// a Sony ARW from the user's camera, which the repository does not carry:
/// these run when examples/_FER2603.ARW is there and are skipped otherwise
enum SonyFixture {
  static let source = Fixture.repo.appending(path: "examples/_FER2603.ARW")
  static var present: Bool { FileManager.default.fileExists(atPath: source.path) }

  // a fresh copy each time, as for mire1: darktable writes an XMP beside it
  static var raw: String {
    let copy = Fixture.scratch.appending(path: "sony-\(UUID().uuidString).ARW")
    try! FileManager.default.copyItem(at: source, to: copy)
    return copy.path
  }
}

@Suite(.serialized, .enabled(if: SonyFixture.present, "examples/_FER2603.ARW is not there")) @MainActor
struct ArwTests {
  @Test func opensAsABayerRaw() throws {
    let s = try #require(Fixture.engine.open(path: SonyFixture.raw))
    #expect(s.image.isSuperset(of: [.raw, .bayer, .integerRaw]))
    #expect(s.image.isDisjoint(with: [.xtrans, .bayer4, .monochrome, .sraw]))
  }

  @Test func rendersInTheImagesAspect() throws {
    let s = try #require(Fixture.engine.open(path: SonyFixture.raw))
    s.setViewport(width: 1200, height: 1200)
    let frame = try #require(s.render())
    // a 3:2 landscape sensor, fitted to the viewport
    #expect(frame.width == 1200 && frame.height == 800)
    let level = meanLevel(frame)
    #expect(level > 0.05 && level < 0.6)
  }

  // the camera's white balance, and the default demosaic of a Bayer sensor
  @Test func startsFromTheCamerasSettings() throws {
    let s = try #require(Fixture.engine.open(path: SonyFixture.raw))
    let red = try #require(s.get(op: "temperature", field: "red"))
    let blue = try #require(s.get(op: "temperature", field: "blue"))
    #expect(red > 1.5 && blue > 1.1)
    #expect(s.get(op: "demosaic", field: "demosaicing_method") == 5)  // RCD

    let modules = s.modules()
    let demosaic = try #require(modules.first { $0.op == "demosaic" })
    let method = try #require(demosaic.fields.first { $0.name == "demosaicing_method" })
    let values = Dictionary(uniqueKeysWithValues: demosaic.fields.map { ($0.name, $0.value) })
    let offered = ParamRules.options(of: method, in: demosaic, values: values, image: s.image).map(\.value)
    #expect(offered.contains(1) && !offered.contains(1025))  // AMaZE, not Markesteijn

    // color calibration takes its illuminant from white balance, so the
    // coefficients stay the control to edit
    let others = Dictionary(grouping: modules, by: \.op).mapValues {
      $0.map { m in
        ParamRules.OtherModule(enabled: m.enabled,
                               values: Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) }))
      }
    }
    let temperature = try #require(modules.first { $0.op == "temperature" })
    let shown = ParamRules.visibleFields(
      of: temperature, values: Dictionary(uniqueKeysWithValues: temperature.fields.map { ($0.name, $0.value) }),
      image: s.image, others: others).map(\.name)
    #expect(shown.contains("red") && shown.contains("blue"))
    #expect(!shown.contains("various"))
  }

  @Test func editsAreSavedAndReopened() throws {
    let path = SonyFixture.raw
    let s = try #require(Fixture.engine.open(path: path))
    #expect(s.set(op: "exposure", field: "exposure", value: 1.25))
    #expect(s.set(op: "temperature", field: "red", value: 2.2))
    #expect(s.save())
    let xmp = try String(contentsOfFile: path + ".xmp", encoding: .utf8)
    #expect(xmp.contains(#"darktable:operation="exposure""#))
    let reopened = try #require(Fixture.engine.open(path: path))
    #expect(reopened.get(op: "exposure", field: "exposure") == 1.25)
    #expect(abs((reopened.get(op: "temperature", field: "red") ?? 0) - 2.2) < 1e-6)
  }
}
