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
  @Test func anUneditedFieldChangesNothing() throws {
    #expect(try twoPlaces.edited("0.00", from: -0.000244) == nil)
    #expect(try twoPlaces.edited("0.70", from: 0.6999999) == nil)
  }

  @Test func anEditedFieldGivesTheTypedValue() throws {
    #expect(try twoPlaces.edited("0", from: -0.000244) == 0)
    #expect(try twoPlaces.edited("1.5", from: 0.7) == 1.5)
  }

  // a typo is refused whole: the parser of Foundation's format style read
  // "0.71.5" as 0.71, its valid prefix
  @Test func anEditedFieldRefusesWhatIsNotANumber() {
    for text in ["abc", "0.71.5", "1e", "1e5", "1..5", "--1", "+-1", "1-", "", " ", ".", "-", "1 2", "0,7", "1,23",
                 "12,34,567", "0x10", "inf", "nan", "1/2", "1.5.", "%", "EV"] {
      #expect(throws: (any Error).self, "\(text)") { try twoPlaces.edited(text, from: 0.7) }
    }
  }

  @Test func readsWhatPeopleTypeAroundTheNumber() throws {
    let ev = ValueFormat(fractionLength: 2, unit: " EV", locale: Locale(identifier: "en_US"))
    #expect(try ev.parseStrategy.parse("0.7 EV") == 0.7)
    #expect(try ev.parseStrategy.parse("0.7ev") == 0.7)
    #expect(try ev.parseStrategy.parse(" +1.5 ") == 1.5)
    #expect(try ev.parseStrategy.parse("- 2") == -2)
    #expect(try ev.parseStrategy.parse("\u{2212}0.5 EV") == -0.5)
    #expect(try ev.parseStrategy.parse(".5") == 0.5)
    #expect(try ev.parseStrategy.parse("3.") == 3)
    let percent = ValueFormat(fractionLength: 0, unit: "%", locale: Locale(identifier: "en_US"))
    #expect(try percent.parseStrategy.parse("35%") == 35)
    #expect(try percent.parseStrategy.parse("35 %") == 35)
    let kelvin = ValueFormat(fractionLength: 0, unit: "K", locale: Locale(identifier: "en_US"))
    #expect(try kelvin.parseStrategy.parse("5600K") == 5600)
    #expect(try kelvin.parseStrategy.parse("5,600 K") == 5600)
    let degrees = ValueFormat(fractionLength: 0, unit: "°", locale: Locale(identifier: "en_US"))
    #expect(try degrees.parseStrategy.parse("90°") == 90)
    // option-0 on a US keyboard types º, which looks the same
    #expect(try degrees.parseStrategy.parse("90º") == 90)
  }

  // a unit is read only where it is the field's own: 35% is not 35 EV
  @Test func refusesAnotherUnit() {
    let ev = ValueFormat(fractionLength: 2, unit: " EV", locale: Locale(identifier: "en_US"))
    for text in ["35%", "5600K", "90°", "0.7 EVV", "EV 0.7", "0.7 E"] {
      #expect(throws: (any Error).self, "\(text)") { try ev.parseStrategy.parse(text) }
    }
    #expect(throws: (any Error).self) { try twoPlaces.parseStrategy.parse("0.7 EV") }
  }

  @Test func readsACommaDecimalWhereTheLocaleWritesOne() throws {
    let german = ValueFormat(fractionLength: 2, unit: " EV", locale: Locale(identifier: "de_DE"))
    #expect(try german.parseStrategy.parse("0,7") == 0.7)
    #expect(try german.parseStrategy.parse("-1,25 EV") == -1.25)
    #expect(try german.parseStrategy.parse("5.600") == 5600)
    #expect(german.format(0.7) == "0,70")
    #expect(throws: (any Error).self) { try german.parseStrategy.parse("0,71,5") }
    let french = ValueFormat(fractionLength: 0, unit: "K", locale: Locale(identifier: "fr_FR"))
    #expect(try french.parseStrategy.parse("5 600 K") == 5600)
    #expect(try french.parseStrategy.parse("5\u{202F}600") == 5600)
  }
}
