import Foundation
import Testing
@testable import DarktableKit

/// negadoctor's per-channel settings are arrays (negadoctor.c:70-91),
/// which the engine reads and queues element by element
@Suite(.serialized) @MainActor
struct NegadoctorEngineTests {
  @Test func arrayElementsAreListedWithTheImagesDefaults() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let module = try #require(session.modules().first { $0.op == "negadoctor" })
    let names = module.arrayFields.map(\.name)
    #expect(names.contains("Dmin[0]") && names.contains("Dmin[3]"))
    #expect(names.contains("wb_high[2]") && names.contains("wb_low[1]"))
    #expect(!names.contains("Dmin[4]"))
    // init() sets an orange base, not introspection's 1.0 (negadoctor.c:382-392)
    let green = try #require(module.arrayFields.first { $0.name == "Dmin[1]" })
    #expect(abs(green.defaultValue - 0.45) < 1e-6)
    #expect(abs(green.value - 0.45) < 1e-6)
    #expect(green.kind == .float)
    #expect(green.min.map { abs($0 - 0.00001) < 1e-9 } == true && green.max == 1.5)
    // the scalars stay where they were
    #expect(module.fields.contains { $0.name == "D_max" })
    #expect(!module.fields.contains { $0.name.contains("[") })
  }

  @Test func anArrayElementIsQueuedReadBackAndClamped() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    #expect(session.get(op: "negadoctor", field: "Dmin[1]").map { abs($0 - 0.45) < 1e-6 } == true)
    #expect(session.set(op: "negadoctor", field: "Dmin[2]", value: 0.3))
    #expect(session.get(op: "negadoctor", field: "Dmin[2]") == 0.3)
    // the other elements are untouched
    #expect(session.get(op: "negadoctor", field: "Dmin[1]").map { abs($0 - 0.45) < 1e-6 } == true)
    #expect(session.set(op: "negadoctor", field: "wb_high[0]", value: 9))
    #expect(session.get(op: "negadoctor", field: "wb_high[0]") == 2)
  }

  @Test func onlyRealElementsAreFields() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    for name in ["Dmin", "Dmin[4]", "Dmin[", "Dmin[]", "Dmin[0", "Dmin[0]x", "Dmin[-1]", "D_max[0]"] {
      #expect(!session.set(op: "negadoctor", field: name, value: 0.5), "\(name)")
      #expect(session.get(op: "negadoctor", field: name) == nil, "\(name)")
    }
  }

  @Test func aQueuedElementReachesTheParams() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 400, height: 300)
    #expect(session.set(op: "negadoctor", field: "Dmin[2]", value: 0.31))
    _ = try #require(session.render())
    // read from the params now: the queue is empty after a pass
    let value = try #require(session.get(op: "negadoctor", field: "Dmin[2]"))
    #expect(abs(value - 0.31) < 1e-6)
    let module = try #require(session.modules().first { $0.op == "negadoctor" })
    #expect(module.enabled)
    #expect(module.arrayFields.first { $0.name == "Dmin[2]" }.map { abs($0.value - 0.31) < 1e-6 } == true)
    // and the other elements were not
    #expect(module.arrayFields.first { $0.name == "Dmin[1]" }.map { abs($0.value - 0.45) < 1e-6 } == true)
  }
}

/// what negadoctor's samplers read: the image as it enters the module
@Suite(.serialized) @MainActor
struct ModuleInputTests {
  private func mean(_ b: PixelBuffer) -> [Double] {
    var sum = [0.0, 0.0, 0.0]
    for i in stride(from: 0, to: b.pixels.count, by: 4) {
      for c in 0..<3 { sum[c] += Double(b.pixels[i + c]) }
    }
    return sum.map { $0 / Double(b.width * b.height) }
  }

  @Test func theModulesInputIsTheWholeImageScaledDown() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let input = try #require(session.moduleInput(op: "negadoctor", maxSize: 256))
    #expect(max(input.width, input.height) <= 256 && max(input.width, input.height) >= 250)
    #expect(min(input.width, input.height) > 100)
    #expect(mean(input).allSatisfy { $0 > 0.01 })
  }

  @Test func theModuleItselfDoesNotChangeItsInput() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    session.setViewport(width: 400, height: 300)
    let before = try #require(session.moduleInput(op: "negadoctor", maxSize: 128))
    session.setEnabled(op: "negadoctor", true)
    session.set(op: "negadoctor", field: "Dmin[0]", value: 0.2)
    _ = session.render()
    let after = try #require(session.moduleInput(op: "negadoctor", maxSize: 128))
    #expect(zip(mean(before), mean(after)).allSatisfy { abs($0 - $1) < 1e-4 })
    // while a module before it does
    session.set(op: "exposure", field: "exposure", value: 2)
    _ = session.render()
    let brighter = try #require(session.moduleInput(op: "negadoctor", maxSize: 128))
    #expect(mean(brighter)[1] > mean(after)[1] * 1.5)
  }

  private func meanOf(_ b: PixelBuffer, columns: Range<Int>) -> [Double] {
    var sum = [0.0, 0.0, 0.0]
    for y in 0..<b.height {
      for x in columns {
        for c in 0..<3 { sum[c] += Double(b.pixels[(y * b.width + x) * 4 + c]) }
      }
    }
    return sum.map { $0 / Double(b.height * columns.count) }
  }

  @Test func anAreaIsThatPartOfTheInput() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let whole = try #require(session.moduleInput(op: "negadoctor", maxSize: 256))
    let all = try #require(session.moduleInput(op: "negadoctor", area: CGRect(x: 0, y: 0, width: 1, height: 1),
                                               maxSize: 256))
    #expect(all.width == whole.width && all.height == whole.height)
    #expect(zip(mean(all), mean(whole)).allSatisfy { abs($0 / $1 - 1) < 0.01 })
    // the left half, at twice the resolution: the same pixels as the
    // whole image's left half
    let left = try #require(session.moduleInput(op: "negadoctor", area: CGRect(x: 0, y: 0, width: 0.5, height: 1),
                                                maxSize: 256))
    #expect(abs(left.height - 256) <= 1 || abs(left.width - 256) <= 1)
    #expect(abs(Double(left.width) / Double(left.height) - Double(whole.width) / 2 / Double(whole.height)) < 0.02)
    let half = meanOf(whole, columns: 0..<(whole.width / 2))
    #expect(zip(mean(left), half).allSatisfy { abs($0 / $1 - 1) < 0.02 }, "\(mean(left)) \(half)")
    let right = meanOf(whole, columns: (whole.width / 2)..<whole.width)
    #expect(zip(half, right).contains { abs($0 / $1 - 1) > 0.05 }, "the halves should differ")
  }

  @Test func anAreaIsTakenBackThroughTheModulesAfter() throws {
    // a frame around the picture, added after negadoctor: the output's
    // corner is all frame, and its middle a larger share of the input
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let whole = try #require(session.moduleInput(op: "negadoctor", maxSize: 256))
    session.setViewport(width: 400, height: 300)
    session.setEnabled(op: "borders", true)
    #expect(session.set(op: "borders", field: "size", value: 0.3))
    _ = try #require(session.render())
    #expect(session.moduleInput(op: "negadoctor", area: CGRect(x: 0, y: 0, width: 0.05, height: 0.05),
                                maxSize: 256) == nil)
    let all = try #require(session.moduleInput(op: "negadoctor", area: CGRect(x: 0, y: 0, width: 1, height: 1),
                                               maxSize: 256))
    #expect(all.width == whole.width && all.height == whole.height)
    // at full resolution both: an area is never enlarged
    let full = try #require(session.moduleInput(op: "negadoctor", maxSize: 100_000))
    let middle = try #require(session.moduleInput(op: "negadoctor",
                                                  area: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
                                                  maxSize: 100_000))
    #expect(Double(middle.width) > 0.25 * Double(full.width), "\(middle.width) of \(full.width)")
  }

  @Test func anAreaOffTheImageHasNoInput() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    #expect(session.moduleInput(op: "negadoctor", area: CGRect(x: 1.2, y: 0, width: 0.3, height: 1),
                                maxSize: 256) == nil)
  }

  @Test func anUnknownModuleHasNoInput() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    #expect(session.moduleInput(op: "nosuchmodule", maxSize: 128) == nil)
  }
}

/// a scan of a negative, made up: film of the given transmissions under
/// a light of the given color, with clipped sprocket holes
private func scan(_ transmissions: [Double], light: [Double], holes: Int = 0) -> PixelBuffer {
  var pixels: [Float] = []
  for t in transmissions {
    pixels += light.map { Float(t * $0) } + [1]
  }
  for _ in 0..<holes { pixels += [1, 1, 1, 1] }
  return PixelBuffer(width: pixels.count / 4, height: 1, pixels: pixels)
}

/// negadoctor's inversion of one pixel: commit_params() and
/// _process_pixel() (negadoctor.c:238-322), the soft clip left out
private func print(_ pixel: [Double], _ v: [String: Double]) -> [Double] {
  let bw = v["film_stock"] == 0
  return (0..<3).map { c in
    let dmin = bw ? v["Dmin[0]"]! : v["Dmin[\(c)]"]!
    let wbHigh = v["wb_high[\(c)]"] ?? 1, wbLow = v["wb_low[\(c)]"] ?? 1
    let logDensity = -log10(dmin / max(pixel[c], 2.3283064365386963e-10))
    let corrected = wbHigh / v["D_max"]! * logDensity + wbHigh * v["offset"]! * wbLow
    let exposure = v["exposure"]!
    let printLinear = max(-(exposure * pow(10, corrected) - exposure * (1 + v["black"]!)), 0)
    return pow(printLinear, v["gamma"] ?? 4)
  }
}

struct NegadoctorTests {
  // a black-and-white negative: base + fog 0.3, densities to 1.5
  private let densities = (0..<2000).map { 0.3 + 1.2 * Double($0) / 1999 }
  private let warm = [1.0, 0.9, 0.74]
  private var film: [Double] { densities.map { pow(10, -$0) } }

  @Test func anEmptyImageHasNoBase() {
    #expect(Negadoctor.filmBase(in: PixelBuffer(width: 2, height: 1, pixels: [0, 0, 0, 1, 0, 0, 0, 1])) == nil)
  }

  @Test func samplingSetsEveryChannelAsDarktableDoes() {
    let values = Negadoctor.sampledFilmBase([0.7, 0.5, 3])
    #expect(values == ["Dmin[0]": 0.7, "Dmin[1]": 0.5, "Dmin[2]": 1.5])
  }

  @Test func colorFilmGetsDarktablesPickerValues() throws {
    let base = warm.map { $0 * pow(10, -0.3) }
    let image = scan(film + Array(repeating: pow(10, -0.3), count: 100), light: warm)
    var values: [String: Double] = ["film_stock": 1, "exposure": 1, "black": 0, "D_max": 2, "offset": 0]
    for c in 0..<3 { values["Dmin[\(c)]"] = base[c] }
    let auto = Negadoctor.autoPrint(in: image, base: base, values)
    // the densest is 1.2 over the base, at 0.1% from the end
    #expect(abs(auto["D_max"]! - 1.2) < 0.01, "\(auto)")
    #expect(abs(auto["offset"]!) < 0.01, "\(auto)")
    #expect(auto["wb_low[0]"] == nil)
    // the print spans paper black to 0.96 (before the paper grade)
    values.merge(auto) { $1 }
    // the clearest film prints black, the densest white
    let black = print(image.pixels[0..<3].map(Double.init), values)
    let white = print((0..<3).map { Double(image.pixels[1999 * 4 + $0]) }, values)
    for c in 0..<3 {
      #expect(abs(pow(white[c], 1 / 4.0) - 0.96) < 0.02, "\(white)")
      #expect(black[c] < 0.001, "\(black)")
    }
  }

  @Test func blackAndWhiteFilmComesOutNeutralUnderAColoredLight() throws {
    let image = scan(film + Array(repeating: pow(10, -0.3), count: 100), light: warm, holes: 45)
    // the base as the scan shows it, the light's color included
    let base = warm.map { $0 * pow(10, -0.3) }
    var values: [String: Double] = ["film_stock": 0, "exposure": 1, "black": 0.0755, "D_max": 2.2,
                                    "offset": -0.05, "gamma": 5]
    values.merge(Negadoctor.sampledFilmBase(base)) { $1 }
    let auto = Negadoctor.autoPrint(in: image, base: base, values)
    for c in 0..<3 {
      let low = try #require(auto["wb_low[\(c)]"])
      #expect(low >= 0.25 && low <= 2)
    }
    values.merge(auto) { $1 }
    // every tone a gray, from white to black
    var span = (lo: 1.0, hi: 0.0)
    for k in stride(from: 0, to: 2000, by: 100) {
      let out = print((0..<3).map { Double(image.pixels[k * 4 + $0]) }, values)
      #expect(out.max()! - out.min()! < 1e-3 * max(out.max()!, 0.01), "density \(densities[k]): \(out)")
      span = (min(span.lo, out[1]), max(span.hi, out[1]))
    }
    #expect(span.hi > 0.7 && span.lo < 0.01, "\(span)")
  }

  @Test func neutralFilmNeedsNoOffsets() {
    #expect(Negadoctor.neutralOffsets(cast: [0, 0, 0], bias: -0.05) == nil)
    let neutral = Negadoctor.neutralOffsets(cast: [0, -0.02, -0.08], bias: -0.01)
    #expect(neutral != nil)
    if let neutral {
      let sums = (0..<3).map { [0, -0.02, -0.08][$0] + neutral.bias * neutral.wbLow[$0] }
      #expect(sums.max()! - sums.min()! < 1e-9, "\(sums)")
    }
  }
}

@Suite @MainActor
struct NegadoctorLayoutTests {
  @Test func blackAndWhiteFilmHasOneBase() {
    #expect(Negadoctor.filmBaseChannels(.blackAndWhite) == [0])
    #expect(Negadoctor.filmBaseChannels(.color) == [0, 1, 2])
  }

  @Test func everySettingHasAHandMadeControl() throws {
    let session = try #require(Fixture.engine.open(path: Fixture.raw))
    let module = try #require(session.modules().first { $0.op == "negadoctor" })
    let values = Dictionary(uniqueKeysWithValues: module.fields.map { ($0.name, $0.value) })
    let shown = ParamRules.fieldVisibility(of: module, values: values, image: session.image)
      .filter { $0.visibility != .never }
    #expect(shown.isEmpty, "\(shown.map(\.field.name))")
  }
}
