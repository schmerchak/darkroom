import Foundation
import Testing
@testable import DarktableKit

/// spektrafilm's film and paper menus, from its data pack: the choices,
/// what a choice sets, and the settings that depend on the stocks
struct SpektrafilmTests {
  typealias Stock = SpektrafilmPack.Stock

  static func stock(_ stock: String, _ name: String, printing: Bool = false, positive: Bool = false,
                    bw: Bool = false, target: String = "", times: [Double] = []) -> Stock {
    Stock(stock: stock, name: name, hash: UInt32(truncatingIfNeeded: stock.hashValue & 0x7fff_ffff) | 1,
          printing: printing, positive: positive, bw: bw, targetPrint: target, developmentTimes: times)
  }

  // the kinds the 0.3.3 pack has, B&W ones included
  static let gold = stock("kodak_gold_200", "Kodak Gold 200", target: "kodak_portra_endura")
  static let portra = stock("kodak_portra_400", "Kodak Portra 400", target: "kodak_portra_endura")
  static let trix = stock("kodak_trix", "Kodak Tri-X 400", bw: true, times: [5, 6, 7, 8, 9])
  static let doublex = stock("kodak_doublex", "Kodak Eastman Double-X", bw: true, target: "kodak_2302",
                             times: [4, 5, 6.5, 9, 12])
  static let velvia = stock("fujifilm_velvia_100", "Fujifilm Velvia 100", positive: true)
  static let endura = stock("kodak_portra_endura", "Kodak Portra Endura", printing: true)
  static let supra = stock("kodak_supra_endura", "Kodak Supra Endura", printing: true)
  static let bwPaper = stock("ilford_mgfb", "Ilford Multigrade FB", printing: true, bw: true, times: [1, 2, 3])
  static let pack = SpektrafilmPack(state: .ok, directory: "/packs/x", table: "irradiance_xy_tc@0.3.3",
                                    stocks: [velvia, supra, trix, gold, endura, doublex, portra, bwPaper])

  @Test func decodesTheEnginesDescription() throws {
    let json = """
      {"directory":"/d","stocks":[{"stock":"kodak_trix","name":"Kodak Tri-X 400","hash":3000000000,
        "printing":false,"positive":false,"bw":true,"target_print":"","development_times":[5,6,7]}],
       "table":"irradiance_xy_tc@0.3.3","state":"ok"}
      """
    let pack = try JSONDecoder().decode(SpektrafilmPack.self, from: Data(json.utf8))
    #expect(pack.state == .ok)
    #expect(pack.version == "0.3.3")
    let trix = try #require(pack.stocks.first)
    #expect(trix.hash == 3_000_000_000 && trix.bw && trix.developmentTimes == [5, 6, 7])
  }

  @Test func filmsAreGroupedByKindAndSortedByName() {
    let groups = Self.pack.filmGroups
    #expect(groups.map(\.title) == ["Color negative", "Black and white negative", "Color slide"])
    #expect(groups[0].stocks.map(\.stock) == ["kodak_gold_200", "kodak_portra_400"])
    #expect(groups[1].stocks.map(\.stock) == ["kodak_doublex", "kodak_trix"])
    #expect(Self.pack.paperGroups.map(\.title) == ["Color", "Black and white"])
    #expect(Self.pack.paperGroups[0].stocks.map(\.stock) == ["kodak_portra_endura", "kodak_supra_endura"])
  }

  @Test func theFilmIsTheNamedOneOrGold() {
    // spektrafilm.c _current_film_entry() and _fallback_film()
    #expect(Self.pack.film(["film_hash": Double(Self.trix.hash)]) == Self.trix)
    #expect(Self.pack.film(["film_hash": 0]) == Self.gold)
    #expect(Self.pack.film(["film_hash": 12345]) == Self.gold)
    // a scan wants a positive
    #expect(Self.pack.film(["film_hash": 0, "scan_film": 1]) == Self.velvia)
  }

  @Test func theAutomaticPaperFollowsTheFilm() {
    // spektrafilm.c _auto_paper_entry(): the target, then the same channel
    // model, then the first paper
    #expect(Self.pack.autoPaper(for: Self.gold) == Self.endura)
    #expect(Self.pack.autoPaper(for: Self.trix) == Self.bwPaper)
    // Double-X's target is not a paper in the pack
    #expect(Self.pack.autoPaper(for: Self.doublex) == Self.bwPaper)
    let noBW = SpektrafilmPack(state: .ok, directory: "", table: "", stocks: [Self.trix, Self.supra, Self.endura])
    #expect(noBW.autoPaper(for: Self.trix) == Self.endura)
  }

  @Test func thePaperIsNoneWhileScanning() {
    let trix = Double(Self.trix.hash)
    #expect(Self.pack.paper(["film_hash": trix, "scan_film": 1]) == nil)
    #expect(Self.pack.paper(["film_hash": trix]) == Self.bwPaper)
    #expect(Self.pack.paper(["film_hash": trix, "paper_hash": Double(Self.supra.hash)]) == Self.supra)
    #expect(Self.pack.paperChoice(["scan_film": 1]) == .scan)
    #expect(Self.pack.paperChoice([:]) == .automatic)
    #expect(Self.pack.paperChoice(["paper_hash": Double(Self.supra.hash)]) == .stock(Self.supra.hash))
  }

  @Test func choosingAFilmResetsItsDevelopment() {
    // spektrafilm.c _film_changed()
    let edits = Self.pack.choose(film: Self.trix, ["film_hash": Double(Self.gold.hash), "development_min": 3])
    #expect(edits["film_hash"] == Double(Self.trix.hash))
    // the middle of its times
    #expect(edits["development_min"] == 7)
    // on the automatic paper, whose time moves with it
    #expect(edits["print_development_min"] == 2)
    // negative to negative keeps the mode
    #expect(edits["scan_film"] == nil)
  }

  @Test func choosingASlideScansIt() {
    let edits = Self.pack.choose(film: Self.velvia, ["film_hash": Double(Self.gold.hash)])
    #expect(edits["scan_film"] == 1)
    #expect(edits["scan_black_correction"] == 1 && edits["scan_white_correction"] == 1)
    #expect(edits["development_min"] == 0)
    let back = Self.pack.choose(film: Self.trix, ["film_hash": Double(Self.velvia.hash), "scan_film": 1])
    #expect(back["scan_film"] == 0 && back["scan_black_correction"] == 0)
    // a negative scanned by choice stays scanned
    let kept = Self.pack.choose(film: Self.trix, ["film_hash": Double(Self.gold.hash), "scan_film": 1])
    #expect(kept["scan_film"] == nil)
  }

  @Test func choosingAPaper() {
    // spektrafilm.c _paper_changed()
    let trix = ["film_hash": Double(Self.trix.hash)]
    #expect(Self.pack.choose(paper: .scan, trix) == ["scan_film": 1, "paper_hash": 0, "print_development_min": 0])
    #expect(Self.pack.choose(paper: .automatic, trix.merging(["scan_film": 1]) { $1 })
            == ["scan_film": 0, "paper_hash": 0, "print_development_min": 2])
    #expect(Self.pack.choose(paper: .stock(Self.supra.hash), trix)
            == ["scan_film": 0, "paper_hash": Double(Self.supra.hash), "print_development_min": 0])
  }

  @Test func developmentTimesAreTheStocksOwn() {
    #expect(Self.trix.offersDevelopment && !Self.gold.offersDevelopment)
    #expect(Self.trix.developmentDefault == 7 && Self.gold.developmentDefault == 0)
    // 0 is the stock's own default; anything else snaps to the nearest
    #expect(Self.trix.development(at: 0) == 7)
    #expect(Self.trix.development(at: 8.4) == 8)
  }

  @Test func filmFormatsArePresetsOrCustom() {
    #expect(FilmFormat.preset(for: 36)?.label == "35mm")
    #expect(FilmFormat.preset(for: 56)?.label == "6×6")
    #expect(FilmFormat.preset(for: 40) == nil)
    #expect(FilmFormat.still.count == 7 && FilmFormat.cine.count == 7)
  }

  // the rules, given the stocks

  static func visibility(_ field: String, _ values: [String: Double],
                         pack: SpektrafilmPack? = SpektrafilmTests.pack) -> ParamRules.Visibility {
    ParamRules.spektrafilm(field, values, pack: pack)
  }

  @Test func theScanPointsApplyToSlidesAndNegativePaper() {
    let trix = Double(Self.trix.hash), velvia = Double(Self.velvia.hash)
    // a print on negative paper is fitted
    #expect(Self.visibility("scan_black_correction", ["film_hash": trix]) == .shown)
    // a scan of a negative is not
    #expect(Self.visibility("scan_black_correction", ["film_hash": trix, "scan_film": 1])
            == .hidden(because: "Applies to slide film and to prints."))
    #expect(Self.visibility("scan_white_level", ["film_hash": trix, "scan_film": 1, "scan_white_correction": 1])
            == .hidden(because: "Applies to slide film and to prints."))
    #expect(Self.visibility("scan_black_correction", ["film_hash": velvia, "scan_film": 1]) == .shown)
  }

  @Test func withoutAPackOnlyTheStatusShows() {
    let none = SpektrafilmPack(state: .none, directory: "/d", table: "", stocks: [])
    #expect(Self.visibility("exposure_ev", [:], pack: none) == .hidden(because: "Needs the film data."))
    // not known yet: shown as before
    #expect(Self.visibility("exposure_ev", [:], pack: nil) == .shown)
  }

  @Test func theDefaultFilmIsDoubleXOnItsOwnPrintStock() {
    let edits = SpektrafilmPack.defaultFilm { name in Self.pack.stocks.first { $0.stock == name }?.hash ?? 0 }
    // by hash alone: development and paper stay at 0, the film's own
    #expect(edits == ["film_hash": Double(Self.doublex.hash)])
    #expect(Self.pack.film(edits) == Self.doublex)
    #expect(Self.pack.paperChoice(edits) == .automatic)
    #expect(Self.doublex.development(at: edits["development_min"] ?? 0) == 6.5)
  }

  @Test func theMenusSetWhatHasNoControlOfItsOwn() {
    for field in ["scan_film", "development_min", "print_development_min", "film_format_mm"] {
      #expect(Self.visibility(field, [:]) == .never, "\(field)")
    }
  }
}

/// the engine's side: where it looks for the pack, and what it reads
@Suite(.serialized) @MainActor
struct SpektrafilmPackTests {
  /// the pack the app downloaded, if it has; tests do not download
  static let installed = URL.applicationSupportDirectory
    .appending(path: "DarktableApple/darktable/spektrafilm/packs/565f4ec4")

  @Test func readsThePackFromItsOwnDataDirectory() throws {
    let config = Fixture.scratch.appending(path: "config").path
    let none = try #require(Fixture.engine.spektrafilmPack())
    // not darktable's ~/.local/share, which another darktable shares
    #expect(none.state == .none)
    #expect(none.directory == config + "/darktable/spektrafilm")
    #expect(none.stocks.isEmpty)

    guard FileManager.default.fileExists(atPath: Self.installed.path) else { return }
    let packs = Fixture.scratch.appending(path: "config/darktable/spektrafilm/packs")
    try FileManager.default.createDirectory(at: packs, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: packs.appending(path: "565f4ec4"),
                                               withDestinationURL: Self.installed)
    let pack = try #require(Fixture.engine.spektrafilmPack())
    #expect(pack.state == .ok)
    #expect(pack.version == "0.3.3")
    let doublex = try #require(pack.stocks.first { $0.stock == "kodak_doublex" })
    #expect(doublex.bw && !doublex.positive && doublex.developmentTimes == [4, 5, 6.5, 9, 12])
    #expect(doublex.name == "Kodak Double-X 5222")
    let trix = try #require(pack.stocks.first { $0.stock == "kodak_trix" })
    #expect(trix.bw && trix.positive && !trix.offersDevelopment)
    #expect(pack.autoPaper(for: doublex)?.stock == "kodak_2302")
    // the default film's hash needs no pack, and is the pack's
    #expect(Engine.spektrafilmStockHash("kodak_doublex") == doublex.hash)
    let start = SpektrafilmPack.defaultFilm(hash: Engine.spektrafilmStockHash)
    #expect(pack.film(start) == doublex)
    let paper = try #require(pack.paper(start))
    #expect(paper.stock == "kodak_2302" && paper.name == "Kodak Print Film 2302")
    #expect(pack.filmGroups.map(\.title)
            == ["Color negative", "Black and white negative", "Color slide", "Black and white slide"])
    // each stock's tones, as spektrafilm rendered them on the ARW far over
    // and far under exposed: 224.6 and 9.1 of 255 for Double-X on 2302,
    // 218.5 for a color paper's white
    let tones = Fixture.engine.spektrafilmTones()
    #expect(tones.count == pack.stocks.count)
    let print = try #require(tones[paper.hash])
    #expect(abs(print.light - 0.749) < 0.005 && abs(print.dark - 0.0028) < 0.0005)
    let endura = try #require(pack.stocks.first { $0.stock == "kodak_portra_endura" })
    #expect(abs((tones[endura.hash]?.light ?? 0) - 0.705) < 0.005)
    // an edit made with a pack that is not here renders with this one
    #expect(Fixture.engine.spektrafilmPack(pack: 0x1234_5678)?.state == .substitute)
  }

  // after the first, which links the pack
  @Test func aThumbnailWithFilmIsAsOnTheCanvas() async throws {
    guard FileManager.default.fileExists(atPath: Self.installed.path) else { return }
    let tests = ThumbnailTests()
    let s = try tests.open(), plain = try tests.open()
    #expect(s.set(op: "exposure", field: "exposure", value: 1) && plain.set(op: "exposure", field: "exposure", value: 1))
    #expect(s.setEnabled(op: "sigmoid", false) && s.setEnabled(op: "spektrafilm", true))
    let (canvas, thumbnail) = try await tests.compare(s)
    #expect(tests.difference(canvas, thumbnail) < 0.005)
    #expect(tests.difference(canvas, tests.values(try #require(plain.render()))) > 0.02)
  }
}
