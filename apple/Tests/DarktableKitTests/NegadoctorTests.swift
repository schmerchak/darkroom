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
