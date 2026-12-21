import Foundation
import Testing
@testable import DarktableKit

struct ValueFormatTests {
  let twoPlaces = ValueFormat(fractionLength: 2, locale: Locale(identifier: "en_US"))

  @Test func showsTheGivenPlaces() {
    #expect(twoPlaces.format(0.7) == "0.70")
    #expect(twoPlaces.format(-1.25) == "-1.25")
    #expect(ValueFormat(fractionLength: 0, locale: Locale(identifier: "en_US")).format(3) == "3")
  }

  // exposure's black level defaults to -0.000244 on raws
  @Test func showsAValueThatRoundsToZeroWithoutASign() {
    #expect(twoPlaces.format(-0.000244) == "0.00")
    #expect(twoPlaces.format(-0.004) == "0.00")
    #expect(twoPlaces.format(-0.006) == "-0.01")
    #expect(ValueFormat(fractionLength: 0, locale: Locale(identifier: "en_US")).format(-0.4) == "0")
  }

  @Test func parsesWhatPeopleType() throws {
    #expect(try twoPlaces.parseStrategy.parse("1.5") == 1.5)
    #expect(try twoPlaces.parseStrategy.parse("-2") == -2)
    #expect(throws: (any Error).self) { try twoPlaces.parseStrategy.parse("abc") }
  }

  // a field shows the value rounded: committing that text unedited would
  // round the setting itself, -0.000244 to 0
  @Test func anUneditedFieldChangesNothing() {
    #expect(twoPlaces.edited("0.00", from: -0.000244) == nil)
    #expect(twoPlaces.edited("0.70", from: 0.6999999) == nil)
  }

  @Test func anEditedFieldGivesTheTypedValue() {
    #expect(twoPlaces.edited("0", from: -0.000244) == 0)
    #expect(twoPlaces.edited("1.5", from: 0.7) == 1.5)
    #expect(twoPlaces.edited("abc", from: 0.7) == nil)
  }
}
