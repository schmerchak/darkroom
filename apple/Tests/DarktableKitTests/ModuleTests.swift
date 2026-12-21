import Foundation
import Testing
@testable import DarktableKit

@Suite(.serialized) @MainActor
struct ModuleTests {
  func session() throws -> EditSession {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 400, height: 300)
    return s
  }

  @Test func modulesComeInPipelineOrder() throws {
    let modules = try session().modules()
    let ops = modules.map(\.op)
    let raw = try #require(ops.firstIndex(of: "rawprepare"))
    let exposure = try #require(ops.firstIndex(of: "exposure"))
    let colorout = try #require(ops.firstIndex(of: "colorout"))
    #expect(raw < exposure && exposure < colorout)
    // one entry per module instance
    #expect(Set(ops).count == ops.count)
  }

  @Test func exposureDescribesItsParameters() throws {
    let exposure = try #require(try session().modules().first { $0.op == "exposure" })
    #expect(exposure.name == "exposure")
    #expect(exposure.enabled)
    #expect(!exposure.hidden)

    let ev = try #require(exposure.fields.first { $0.name == "exposure" })
    #expect(ev.kind == .float && ev.min == -18 && ev.max == 18 && ev.defaultValue == 0)
    // no $DESCRIPTION: the label is the field name
    #expect(ev.label == "exposure")

    let black = try #require(exposure.fields.first { $0.name == "black" })
    #expect(black.label == "black level correction")

    let mode = try #require(exposure.fields.first { $0.name == "mode" })
    #expect(mode.kind == .choice)
    #expect(mode.options.map(\.label) == ["manual", "automatic"])
    #expect(mode.options.map(\.value) == [0, 1])

    let bias = try #require(exposure.fields.first { $0.name == "compensate_exposure_bias" })
    #expect(bias.kind == .toggle && bias.defaultValue == 0)
  }

  @Test func currentValuesComeWithTheSchema() throws {
    let s = try session()
    let start = try #require(s.get(op: "exposure", field: "exposure"))
    let ev = try #require(s.modules().first { $0.op == "exposure" }?.fields.first { $0.name == "exposure" })
    #expect(ev.value == start)
  }

  @Test func typedValuesRoundTrip() throws {
    let s = try session()
    #expect(s.set(op: "exposure", field: "mode", value: 1))
    #expect(s.get(op: "exposure", field: "mode") == 1)
    #expect(s.set(op: "exposure", field: "compensate_exposure_bias", value: 1))
    #expect(s.get(op: "exposure", field: "compensate_exposure_bias") == 1)
    // the queued value is what the schema reports until it is rendered
    _ = s.render()
    let fields = try #require(s.modules().first { $0.op == "exposure" }?.fields)
    #expect(fields.first { $0.name == "mode" }?.value == 1)
  }

  @Test func disablingAModuleChangesTheRender() throws {
    let s = try session()
    let before = try #require(s.render())
    #expect(s.isEnabled(op: "exposure") == true)
    let generation = s.generation
    #expect(s.setEnabled(op: "exposure", false))
    #expect(s.generation > generation)
    #expect(s.isEnabled(op: "exposure") == false)
    let after = try #require(s.render())
    #expect(s.modules().first { $0.op == "exposure" }?.enabled == false)
    // the raw's default exposure is positive, so the image gets darker
    #expect(meanLevel(after) < meanLevel(before) * 0.95)
  }

  @Test func unknownModulesAndFieldsAreRejected() throws {
    let s = try session()
    #expect(!s.set(op: "nonexistent", field: "x", value: 1))
    #expect(!s.set(op: "exposure", field: "nonexistent", value: 1))
    #expect(!s.setEnabled(op: "nonexistent", true))
    #expect(s.get(op: "exposure", field: "nonexistent") == nil)
    #expect(s.isEnabled(op: "nonexistent") == nil)
  }
}
