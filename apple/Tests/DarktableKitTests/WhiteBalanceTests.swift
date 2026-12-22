import Foundation
import Testing
@testable import DarktableKit

/// white balance as a temperature and a tint: darktable's conversion
/// (temperature.c _temp2mul, _mul2temp) through the camera's matrix, and
/// what each choice of its menu stores
@Suite(.serialized) @MainActor
struct WhiteBalanceTests {
  func open(_ path: String) throws -> (EditSession, WhiteBalance) {
    let s = try #require(Fixture.engine.open(path: path))
    let wb = try #require(s.whiteBalance())
    return (s, wb)
  }

  func stored(_ s: EditSession) -> [Double] {
    WhiteBalance.channels.map { s.get(op: "temperature", field: $0) ?? .nan }
  }

  func close(_ a: [Double], _ b: [Double], _ tolerance: Double) -> Bool {
    zip(a.prefix(3), b.prefix(3)).allSatisfy { abs($0 - $1) <= tolerance * max(1, abs($1)) }
  }

  @Test func multipliersGoThroughTemperatureAndBackUnchanged() throws {
    let (_, wb) = try open(Fixture.raw)
    #expect(wb.convertible)
    for t in stride(from: 2000.0, through: 24000, by: 250) {
      for tint in [0.2, 0.5, 0.8, 0.95, 1.0, 1.05, 1.3, 1.8, 2.3] {
        let c = wb.coefficients(temperature: t, tint: tint)
        // the camera cannot see light of every temperature and tint
        guard WhiteBalance.storable(c) else { continue }
        let back = wb.temperature(of: c)
        #expect(back.exact, "\(t) K, tint \(tint)")
        #expect(close(wb.coefficients(temperature: back.temperature, tint: back.tint), c, 1e-9),
                "\(t) K, tint \(tint)")
      }
    }
  }

  // temperature.c switches from a blackbody's spectrum to CIE daylight at
  // 4000 K, where the two disagree: from about 3900 to 4100 K two
  // temperatures, at slightly different tints, give the same multipliers.
  // there either one comes back, and gives the multipliers back
  @Test func temperatureGoesThroughMultipliersAndBackUnchanged() throws {
    let (_, wb) = try open(Fixture.raw)
    for t in stride(from: 1950.0, through: 24900, by: 97) {
      for tint in [0.14, 0.6, 1.0, 1.7, 2.3] {
        let c = wb.coefficients(temperature: t, tint: tint)
        guard WhiteBalance.storable(c) else { continue }
        let back = wb.temperature(of: c)
        #expect(close(wb.coefficients(temperature: back.temperature, tint: back.tint), c, 1e-9),
                "\(t) K, tint \(tint): \(back)")
        if (3850...4150).contains(t) { continue }
        #expect(abs(back.temperature - t) < 1e-6 * t, "\(t) K, tint \(tint): \(back.temperature)")
        #expect(abs(back.tint - tint) < 1e-9, "\(t) K, tint \(tint): \(back.tint)")
      }
    }
    // the seam
    let a = wb.temperature(of: wb.coefficients(temperature: 3987, tint: 1))
    #expect(abs(a.temperature - 4089) < 1)
  }

  // what is stored is a float: converted back, it lands within a fraction
  // of a kelvin, so the sliders do not creep as an edit is read back
  @Test func storedMultipliersReadBackAtTheirTemperature() throws {
    let (_, wb) = try open(Fixture.raw)
    for t in [2500.0, 3200, 4500, 5500, 6500, 9000, 15000] {
      let c = wb.coefficients(temperature: t, tint: 1.1).map { Double(Float($0)) }
      let back = wb.temperature(of: c)
      #expect(abs(back.temperature - t) < 0.002 * t / 100, "\(t) K: \(back.temperature)")
      #expect(abs(back.tint - 1.1) < 1e-5)
    }
  }

  // the camera reference is D65 daylight through the same matrix
  @Test func daylightIsAboutD65() throws {
    for path in [Fixture.raw] + (SonyFixture.present ? [SonyFixture.raw] : []) {
      let (_, wb) = try open(path)
      let d = wb.temperature(of: wb.daylight)
      #expect(abs(d.temperature - 6504) < 100, "\(d.temperature)")
      #expect(abs(d.tint - 1) < 0.03, "\(d.tint)")
    }
  }

  // temperature.c's tooltip: from magenta (below 1) to green (above 1)
  @Test func moreTintIsGreenerAndMoreKelvinIsWarmer() throws {
    let (_, wb) = try open(Fixture.raw)
    let neutral = wb.coefficients(temperature: 5000, tint: 1)
    let green = wb.coefficients(temperature: 5000, tint: 1.3)
    // a larger green multiplier relative to red and blue
    #expect(green[0] < neutral[0] && green[2] < neutral[2])
    // balancing for warmer light makes the image bluer: less red, more blue
    let warm = wb.coefficients(temperature: 3000, tint: 1)
    #expect(warm[0] < neutral[0] && warm[2] > neutral[2])
  }

  @Test func convertingIsCheap() throws {
    let (_, wb) = try open(Fixture.raw)
    let c = wb.coefficients(temperature: 5321, tint: 1.07)
    let clock = ContinuousClock()
    let took = clock.measure { for _ in 0..<100 { _ = wb.temperature(of: c) } }
    // well under a millisecond each, so a drag can convert on the main thread
    #expect(took / 100 < .microseconds(500), "\(took / 100)")
  }

  // LibRaw's raw-identify reads the camera's own as-shot multipliers:
  // 2166/1024/1432 for mire1 (EOS 40D)
  @Test func asShotIsTheCamerasAndTheDefault() throws {
    let (s, wb) = try open(Fixture.raw)
    #expect(close(wb.asShot, [2166 / 1024.0, 1, 1432 / 1024.0], 1e-4), "\(wb.asShot)")
    #expect(s.get(op: "temperature", field: "preset") == Double(WhiteBalance.Stored.asShot))
    #expect(wb.mode(preset: WhiteBalance.Stored.asShot, stored: stored(s)) == .asShot)
    #expect(close(wb.applied(preset: 0, stored: [9, 9, 9, 9]), wb.asShot, 0))
  }

  // 2501/1024/1642 by raw-identify for the user's ILCE-7CM2
  @Test(.enabled(if: SonyFixture.present)) func sonyAsShotIsTheCameras() throws {
    let (s, wb) = try open(SonyFixture.raw)
    #expect(close(wb.asShot, [2501 / 1024.0, 1, 1642 / 1024.0], 1e-4), "\(wb.asShot)")
    #expect(close(stored(s), wb.asShot, 1e-6))
    // darktable lists the camera's presets, each name once
    let names = wb.presets.map(\.name)
    #expect(names.contains("daylight") && names.contains("tungsten") && names.contains("2500k"))
    #expect(Set(names).count == names.count)
    let daylight = try #require(wb.presets.first { $0.name == "daylight" })
    #expect(daylight.tuningRange == -14...14)
    #expect(daylight.position == 5)
    // LibRaw reads this camera's daylight as 2483/1024/1663; darktable's
    // list was measured on another body
    #expect(close(try #require(daylight.coefficients(tuning: 0)), [2483 / 1024.0, 1, 1663 / 1024.0], 1e-2))
  }

  @Test func presetsAreListedAtTheirMenuPositions() throws {
    let (_, wb) = try open(Fixture.raw)
    // the EOS 40D's presets, without tunings
    #expect(wb.presets.map(\.name) == ["daylight", "shade", "cloudy", "tungsten", "fluorescent", "flash"])
    #expect(wb.presets.map(\.position) == Array(5...10))
    #expect(wb.presets.allSatisfy { !$0.tunable })
  }

  @Test func storedParamsAreLabeledAsDarktableLabelsThem() throws {
    let (_, wb) = try open(Fixture.raw)
    let shade = try #require(wb.presets.first { $0.name == "shade" })
    let shadeCoefficients = try #require(shade.coefficients(tuning: 0))
    // legacy params have no mode: their multipliers say which
    #expect(wb.mode(preset: -1, stored: wb.asShot) == .asShot)
    #expect(wb.mode(preset: -1, stored: wb.daylight) == .daylight)
    #expect(wb.mode(preset: -1, stored: shadeCoefficients) == .camera(position: shade.position, tuning: 0))
    #expect(wb.mode(preset: -1, stored: [1.5, 1, 1.5, 0]) == .custom)
    // a saved camera preset that its multipliers no longer match is custom
    #expect(wb.mode(preset: shade.position, stored: [1.5, 1, 1.5, 0]) == .custom)
    // picked from an area, or set by hand
    #expect(wb.mode(preset: 1, stored: shadeCoefficients) == .custom)
    #expect(wb.mode(preset: 2, stored: wb.asShot) == .custom)
  }

  @Test func fineTuningInterpolatesBetweenListedTunings() {
    let preset = WhiteBalance.CameraPreset(position: 5, name: "Daylight", tunings: [
      .init(tuning: -2, coefficients: [2, 1, 1, 0]),
      .init(tuning: 2, coefficients: [1, 1, 2, 0]),
    ])
    #expect(preset.coefficients(tuning: -2) == [2, 1, 1, 0])
    // dt_wb_preset_interpolate(): harmonic, half way
    let mid = try! #require(preset.coefficients(tuning: 0))
    #expect(abs(mid[0] - 4.0 / 3) < 1e-12 && abs(mid[2] - 4.0 / 3) < 1e-12)
    #expect(preset.coefficients(tuning: 3) == nil)
    #expect(preset.neutralTuning == 0)
  }

  @Test func eachChoiceStoresItsModeAndMultipliers() throws {
    let (_, wb) = try open(Fixture.raw)
    let custom = [1.7, 1, 1.9, 1]
    #expect(wb.values(for: .asShot, custom: custom)?["preset"] == 0)
    #expect(wb.values(for: .asShot, custom: custom)?["red"] == wb.asShot[0])
    #expect(wb.values(for: .daylight, custom: custom)?["preset"] == 3)
    #expect(wb.values(for: .daylight, custom: custom)?["blue"] == wb.daylight[2])
    #expect(wb.values(for: .custom, custom: custom) == ["preset": 2, "red": 1.7, "green": 1, "blue": 1.9, "various": 1])
    let flash = try #require(wb.presets.last)
    #expect(wb.values(for: .camera(position: flash.position, tuning: 0), custom: custom)?["preset"]
            == Double(flash.position))
    #expect(wb.values(for: .camera(position: 99, tuning: 0), custom: custom) == nil)
    // a three-color sensor's fourth multiplier is not finite: not stored
    let byHand = wb.values(temperature: 4000, tint: 1)
    #expect(byHand["preset"] == 2 && byHand["various"] == nil && byHand["red"] != nil)
  }

  // through the engine: a temperature renders, reads back at the same
  // temperature, and going back to as shot renders as the image opened
  @Test func aTemperatureRendersAndAsShotComesBack() throws {
    let (s, wb) = try open(Fixture.raw)
    s.setViewport(width: 300, height: 200)
    let before = try #require(s.render())
    let opened = meanLevel(before)
    let warm = wb.values(temperature: 3000, tint: 1)
    s.batch { for (k, v) in warm { s.set(op: "temperature", field: k, value: v) } }
    let tungsten = try #require(s.render())
    let preset = Int(try #require(s.get(op: "temperature", field: "preset")))
    let back = wb.temperature(of: wb.applied(preset: preset, stored: stored(s)))
    #expect(abs(back.temperature - 3000) < 0.1 && abs(back.tint - 1) < 1e-5)
    // balanced for tungsten light, daylight turns blue
    func blueOverRed(_ f: Frame) -> Double {
      var r = 0.0, b = 0.0
      for i in stride(from: 0, to: f.pixels.count, by: 4) { r += Double(f.pixels[i]); b += Double(f.pixels[i + 2]) }
      return b / r
    }
    #expect(blueOverRed(tungsten) > blueOverRed(before) * 1.2)
    let asShot = try #require(wb.values(for: .asShot, custom: []))
    s.batch { for (k, v) in asShot { s.set(op: "temperature", field: k, value: v) } }
    let again = try #require(s.render())
    #expect(abs(meanLevel(again) - opened) < 1e-6)
    #expect(abs(blueOverRed(again) - blueOverRed(before)) < 1e-6)
  }
}
