import Foundation
import Testing
@testable import DarktableKit

/// a menu's choices that don't apply: those that never apply to the image
/// are left out and come back grayed, with a reason, under Show Hidden
/// Settings; those another setting would unlock are listed grayed, saying
/// which setting
@Suite(.serialized) @MainActor
struct MenuChoiceTests {
  let session: EditSession
  let modules: [String: ModuleInfo]

  init() throws {
    session = try #require(Fixture.engine.open(path: Fixture.raw))
    modules = Dictionary(session.modules().filter { $0.instance == 0 }.map { ($0.op, $0) },
                         uniquingKeysWith: { a, _ in a })
  }

  func offers(_ op: String, _ field: String, image: ImageTraits,
              _ values: [String: Double] = [:]) throws -> [Int: ParamRules.Offer] {
    let m = try #require(modules[op])
    let f = try #require(m.fields.first { $0.name == field })
    var all = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    all.merge(values) { _, new in new }
    return Dictionary(uniqueKeysWithValues: f.options.map {
      ($0.value, ParamRules.offer(of: $0.value, field: field, op: op, values: all, image: image))
    })
  }

  func listed(_ op: String, _ field: String, image: ImageTraits, current: Int,
              showHidden: Bool) throws -> [Int: ParamRules.Offer] {
    let m = try #require(modules[op])
    let f = try #require(m.fields.first { $0.name == field })
    var all = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
    all[field] = Double(current)
    let choices = ParamRules.choices(of: f, in: m, values: all, image: image, showHidden: showHidden)
    return Dictionary(uniqueKeysWithValues: choices.map { ($0.option.value, $0.offer) })
  }

  static let bayer: ImageTraits = [.raw, .bayer]
  static let xtrans: ImageTraits = [.raw, .xtrans]
  static let fourColor: ImageTraits = [.raw, .bayer4]
  static let notRaw: ImageTraits = []

  // highlights.c reload_defaults (1313-1338)
  @Test func highlightsOffersTheModesOfTheSensor() throws {
    let bayer = try offers("highlights", "mode", image: Self.bayer)
    for mode in [5, 1, 0, 4, 3] { #expect(bayer[mode] == .offered, "\(mode)") }
    #expect(bayer[2] == .never)  // reconstruct color: in no menu
    let xtrans = try offers("highlights", "mode", image: Self.xtrans)
    #expect(xtrans[3] == .hidden(because: "Needs a Bayer sensor."))
    #expect(xtrans[4] == .offered && xtrans[1] == .offered)
    let jpeg = try offers("highlights", "mode", image: Self.notRaw)
    #expect(jpeg[0] == .offered && jpeg[5] == .hidden(because: "Needs a raw file."))
    #expect(try offers("highlights", "mode", image: Self.fourColor)[5]
            == .hidden(because: "Doesn't apply to four-color sensors."))
    #expect(try offers("highlights", "mode", image: [.raw, .sraw])[1]
            == .hidden(because: "Needs a sensor with a color filter array."))
  }

  @Test func demosaicHidesOtherSensorsMethods() throws {
    let bayer = try offers("demosaic", "demosaicing_method", image: Self.bayer)
    #expect(bayer[5] == .offered && bayer[1] == .offered)
    #expect(bayer[1025] == .hidden(because: "Needs an X-Trans sensor."))
    #expect(bayer[7] == .hidden(because: "Needs a monochrome sensor."))
    let xtrans = try offers("demosaic", "demosaicing_method", image: Self.xtrans)
    #expect(xtrans[1025] == .offered && xtrans[5] == .hidden(because: "Needs a Bayer sensor."))
    #expect(try offers("demosaic", "demosaicing_method", image: Self.fourColor)[5]
            == .hidden(because: "Doesn't apply to four-color sensors."))
  }

  @Test func theVarianceModeIsHiddenAndTheUnusedToolNeverListed() throws {
    #expect(try offers("denoiseprofile", "mode", image: Self.bayer)[2]
            == .hidden(because: "A diagnostic mode, which darktable offers only when a preference asks for it."))
    #expect(try offers("retouch", "algorithm", image: Self.bayer)[0] == .never)
  }

  @Test func showHiddenSettingsListsHiddenChoicesOnly() throws {
    let off = try listed("demosaic", "demosaicing_method", image: Self.bayer, current: 5, showHidden: false)
    #expect(off[1025] == nil && off[5] == .offered)
    let on = try listed("demosaic", "demosaicing_method", image: Self.bayer, current: 5, showHidden: true)
    #expect(on[1025] == .hidden(because: "Needs an X-Trans sensor."))
    // never is never listed
    #expect(try listed("retouch", "algorithm", image: Self.bayer, current: 2, showHidden: true)[0] == nil)
    #expect(try listed("highlights", "mode", image: Self.bayer, current: 5, showHidden: true)[2] == nil)
  }

  @Test func theCurrentValueIsAlwaysListedAndOffered() throws {
    // an edit made on another sensor's method, as darktable keeps it
    let kept = try listed("demosaic", "demosaicing_method", image: Self.bayer, current: 1025, showHidden: false)
    #expect(kept[1025] == .offered)
    #expect(try listed("highlights", "mode", image: Self.bayer, current: 2, showHidden: false)[2] == .offered)
  }

  /// the classification of every rule, over every menu and sensor: a
  /// hidden or unavailable choice gives a sentence for its reason
  @Test func everyChoiceThatIsNotOfferedSaysWhy() throws {
    var hidden = 0
    for image in [Self.bayer, Self.xtrans, Self.fourColor, Self.notRaw, [.raw, .sraw, .monochrome]] as [ImageTraits] {
      for m in modules.values {
        let values = Dictionary(uniqueKeysWithValues: m.fields.map { ($0.name, $0.value) })
        for f in m.fields where f.kind == .choice {
          for o in f.options where !o.legacy {
            switch ParamRules.offer(of: o.value, field: f.name, op: m.op, values: values, image: image) {
            case .hidden(let why), .unavailable(let why):
              hidden += 1
              #expect(why.first?.isUppercase == true && why.hasSuffix("."), "\(m.op).\(f.name)=\(o.value): \(why)")
            case .offered, .never: break
            }
          }
        }
      }
    }
    #expect(hidden > 0)
  }

  // temperature.c _update_controls_lock(): color calibration adapting
  // sets the white balance; the camera presets wait for it
  @Test func cameraPresetsAreUnavailableWhileColorCalibrationAdapts() {
    func cc(_ values: [String: Double], enabled: Bool = true) -> [String: [ParamRules.OtherModule]] {
      ["channelmixerrgb": [ParamRules.OtherModule(enabled: enabled, values: values)]]
    }
    #expect(ParamRules.cameraPresetOffer(image: Self.bayer, others: [:]) == .offered)
    #expect(ParamRules.cameraPresetOffer(image: Self.bayer, others: cc(["illuminant": 11])) == .offered)
    #expect(ParamRules.cameraPresetOffer(image: Self.bayer, others: cc(["illuminant": 2], enabled: false)) == .offered)
    guard case .unavailable(let why) = ParamRules.cameraPresetOffer(image: Self.bayer,
                                                                   others: cc(["illuminant": 2, "adaptation": 1]))
    else { Issue.record("not unavailable"); return }
    #expect(why.contains("adaptation to none"))
    guard case .unavailable(let camera) = ParamRules.cameraPresetOffer(image: Self.bayer,
                                                                      others: cc(["illuminant": 10]))
    else { Issue.record("not unavailable"); return }
    #expect(camera.contains("another illuminant"))
  }
}
