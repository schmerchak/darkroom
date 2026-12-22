import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import CDTEngine
@testable import DarktableKit

/// colorin's profiles: the input profiles that apply to the open image,
/// in darktable's menu order (colorin.c, update_profile_list), and the
/// working profiles
@Suite(.serialized) @MainActor
struct InputProfileTests {
  /// a JPEG whose pixels are Display P3's pure red and green, with the
  /// Display P3 profile embedded
  static var p3Jpeg: String {
    let url = Fixture.scratch.appending(path: "p3-\(UUID().uuidString).jpg")
    let space = CGColorSpace(name: CGColorSpace.displayP3)!
    let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(colorSpace: space, components: [1, 0, 0, 1])!)
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
    context.setFillColor(CGColor(colorSpace: space, components: [0, 1, 0, 1])!)
    context.fill(CGRect(x: 0, y: 32, width: 64, height: 32))
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!,
                               [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return url.path
  }

  /// the profile colorin's params name
  func selected(_ s: EditSession, _ slot: ProfileSlot, in list: [ColorProfile]) -> ColorProfile? {
    guard let type = s.get(op: slot.op, field: slot.typeField) else { return nil }
    return ColorProfile.selected(in: list, type: Int(type), filename: s.text(op: slot.op, field: slot.fileField) ?? "")
  }

  /// the largest difference of a channel mean between two frames
  func difference(_ a: Frame, _ b: Frame) -> Double {
    func means(_ f: Frame) -> [Double] {
      var sum = [0.0, 0.0, 0.0]
      for i in stride(from: 0, to: f.pixels.count, by: 4) {
        for c in 0..<3 { sum[c] += Double(f.pixels[i + c]) }
      }
      return sum.map { $0 / Double(f.pixels.count / 4) }
    }
    return zip(means(a), means(b)).map { abs($0 - $1) }.max() ?? 0
  }

  @Test func aRawOffersItsMatricesBeforeTheBuiltInProfiles() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    let profiles = s.inputProfiles()
    let types = profiles.map(\.type)
    // a raw has no embedded ICC; its camera matrices come first
    #expect(!types.contains(ColorProfile.embeddedICC))
    #expect(types.first == ColorProfile.standardMatrix)
    let srgb = try #require(types.firstIndex(of: ColorProfile.srgb))
    #expect(types.firstIndex(of: ColorProfile.standardMatrix)! < srgb)
    #expect(types.contains(ColorProfile.linearRec2020))
    #expect(!types.contains(8))  // the display
    #expect(Set(profiles).count == profiles.count)
    #expect(profiles.allSatisfy { !$0.name.isEmpty })
    // what the image starts with is one of them
    #expect(selected(s, .input, in: profiles) != nil)
  }

  @Test func aJpegWithAProfileOffersItFirstAndStartsWithIt() throws {
    let s = try #require(Fixture.engine.open(path: Self.p3Jpeg))
    s.setViewport(width: 64, height: 64)
    _ = try #require(s.render())
    let profiles = s.inputProfiles()
    #expect(profiles.first?.type == ColorProfile.embeddedICC)
    #expect(!profiles.contains { $0.type == ColorProfile.standardMatrix })
    #expect(selected(s, .input, in: profiles)?.type == ColorProfile.embeddedICC)
  }

  @Test func theInputProfileChangesTheRender() throws {
    // a JPEG: its P3 red read as sRGB is less saturated than read through
    // its own profile
    let jpeg = try #require(Fixture.engine.open(path: Self.p3Jpeg))
    jpeg.setViewport(width: 64, height: 64)
    let embedded = try #require(jpeg.render())
    let srgb = try #require(jpeg.inputProfiles().first { $0.type == ColorProfile.srgb })
    #expect(jpeg.setProfile(.input, srgb))
    let asSRGB = try #require(jpeg.render())
    #expect(difference(embedded, asSRGB) > 0.01)
    #expect(selected(jpeg, .input, in: jpeg.inputProfiles()) == srgb)

    // a raw
    let raw = try #require(Fixture.engine.open(path: Fixture.raw))
    raw.setViewport(width: 200, height: 150)
    let before = try #require(raw.render())
    let rec2020 = try #require(raw.inputProfiles().first { $0.type == ColorProfile.linearRec2020 })
    #expect(raw.setProfile(.input, rec2020))
    let after = try #require(raw.render())
    #expect(difference(before, after) > 0.01)
  }

  @Test func workingProfilesAreDarktablesList() throws {
    let profiles = Fixture.engine.workProfiles()
    let types = profiles.map(\.type)
    #expect(types.contains(ColorProfile.linearRec2020))
    #expect(!types.contains(ColorProfile.srgb) || types.contains(2))
    #expect(!types.contains(8))
    #expect(Set(profiles).count == profiles.count)
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    #expect(selected(s, .work, in: profiles)?.type == ColorProfile.linearRec2020)
  }

  /// darktable rebuilds the pipe for a new working profile, since modules
  /// after colorin read it when committed: the edit renders as it does
  /// opened afresh. (color balance rgb's gamut bounds, the one such reader
  /// among these modules, leave this chart's pixels as they are, so the
  /// test also passes with colorin alone committed)
  @Test func aNewWorkingProfileRendersAsTheSavedEditOpenedAgain() throws {
    let path = Fixture.raw
    let s = try #require(Fixture.engine.open(path: path))
    s.setViewport(width: 200, height: 150)
    s.setEnabled(op: "colorbalancergb", true)
    // color balance rgb keeps the working gamut's bounds, made when it is
    // committed, for its saturation
    s.set(op: "colorbalancergb", field: "chroma_global", value: 1)
    s.set(op: "colorbalancergb", field: "saturation_global", value: 0.8)
    // colorin last in the history: darktable then updates its history
    // item, and only the top module is committed again (develop.c,
    // _dev_add_history_item_ext)
    let prophoto = try #require(Fixture.engine.workProfiles().first { $0.type == 21 })
    #expect(s.setProfile(.work, prophoto))
    let before = try #require(s.render())
    let srgb = try #require(Fixture.engine.workProfiles().first { $0.type == ColorProfile.srgb })
    #expect(s.setProfile(.work, srgb))
    let after = try #require(s.render())
    #expect(difference(before, after) > 0.002)
    #expect(s.save())

    let reopened = try #require(Fixture.engine.open(path: path))
    reopened.setViewport(width: 200, height: 150)
    let fresh = try #require(reopened.render())
    #expect(difference(after, fresh) < 1e-4)
  }

  @Test func undoingAProfilePickBringsBackTheRender() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    s.setViewport(width: 200, height: 150)
    let base = try #require(s.render())
    let start = selected(s, .input, in: s.inputProfiles())
    let checkpoint = s.checkpoint()
    let rec2020 = try #require(s.inputProfiles().first { $0.type == ColorProfile.linearRec2020 })
    let prophoto = try #require(Fixture.engine.workProfiles().first { $0.type == 21 })
    s.batch {
      s.setProfile(.input, rec2020)
      s.setProfile(.work, prophoto)
    }
    _ = try #require(s.render())
    s.restore(checkpoint)
    let undone = try #require(s.render())
    #expect(difference(base, undone) < 1e-5)
    #expect(selected(s, .input, in: s.inputProfiles()) == start)
  }

  @Test func picksAreSkippedWhenNothingChanges() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    _ = try #require(s.render())
    let current = try #require(selected(s, .input, in: s.inputProfiles()))
    let history = s.history
    #expect(s.setProfile(.input, current))
    _ = try #require(s.render())
    #expect(s.history == history)
  }

  @Test func anICCFileIsFoundByItsFileName() {
    let file = ColorProfile(type: ColorProfile.file, filename: "/Users/x/.config/darktable/color/in/a.icc", name: "A")
    // darktable compares base names: params may hold either form
    // (dt_colorspaces_is_profile_equal)
    #expect(ColorProfile.selected(in: [file], type: ColorProfile.file, filename: "a.icc") == file)
    #expect(ColorProfile.selected(in: [file], type: ColorProfile.file, filename: "/elsewhere/a.icc") == file)
    #expect(ColorProfile.selected(in: [file], type: ColorProfile.file, filename: "b.icc") == nil)
  }

  // darktable's test profiles are left out unless the edit uses one
  @Test func testProfilesAreOfferedOnlyWhenInUse() throws {
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    let all = s.inputProfiles()
    let brg = try #require(all.first { $0.type == Int(DTE_COLORSPACE_BRG) })
    #expect(all.contains { $0.type == Int(DTE_COLORSPACE_INFRARED) })
    let offered = ColorProfile.offered(all, selected: all.first)
    #expect(offered.count == all.count - 2)
    #expect(!offered.contains { ColorProfile.testing.contains($0.type) })
    // Lab, XYZ and the HDR ones stay
    #expect(offered.contains { $0.name.lowercased().contains("lab") })
    #expect(ColorProfile.offered(all, selected: brg).contains(brg))
  }
}
