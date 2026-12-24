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

  // as no other edit writes it, but nothing stops one
  @Test(arguments: [Double.infinity, 1e10, .nan]) func aHashThatIsNoneNamesNoStock(hash: Double) {
    #expect(Self.pack.film(["film_hash": hash]) == Self.pack.film([:]))
    #expect(Self.pack.paper(["paper_hash": hash]) == Self.pack.paper([:]))
    #expect(Self.pack.paperChoice(["paper_hash": hash]) == .automatic)
    #expect(FilmLevels.positions(["tonecurve_nodes[0]": hash], tones: StockTones(light: 0.7, dark: 0.003)) == .init())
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
  nonisolated static let installed = URL.applicationSupportDirectory
    .appending(path: "DarktableApple/darktable/spektrafilm/packs/565f4ec4")

  nonisolated static let isInstalled = FileManager.default.fileExists(atPath: installed.path)

  /// what the engine finds before the installed pack is linked into the
  /// tests' data directory, and with it. whichever test asks first links it
  static let found: (before: SpektrafilmPack?, linked: SpektrafilmPack?) = {
    let before = Fixture.engine.spektrafilmPack()
    let packs = Fixture.scratch.appending(path: "config/darktable/spektrafilm/packs")
    try! FileManager.default.createDirectory(at: packs, withIntermediateDirectories: true)
    if isInstalled {
      try! FileManager.default.createSymbolicLink(at: packs.appending(path: "565f4ec4"), withDestinationURL: installed)
    }
    return (before, Fixture.engine.spektrafilmPack())
  }()

  @Test func looksForThePackInItsOwnDataDirectory() throws {
    let none = try #require(Self.found.before)
    // not darktable's ~/.local/share, which another darktable shares
    #expect(none.state == .none)
    #expect(none.directory == Fixture.scratch.appending(path: "config").path + "/darktable/spektrafilm")
    #expect(none.stocks.isEmpty)
  }

  @Test(.enabled(if: isInstalled, "the film data pack is not installed")) func readsTheInstalledPack() throws {
    let pack = try #require(Self.found.linked)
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

  @Test(.enabled(if: isInstalled, "the film data pack is not installed"))
  func aThumbnailWithFilmIsAsOnTheCanvas() async throws {
    #expect(Self.found.linked?.state == .ok)
    let tests = ThumbnailTests()
    let s = try tests.open(), plain = try tests.open()
    #expect(s.set(op: "exposure", field: "exposure", value: 1) && plain.set(op: "exposure", field: "exposure", value: 1))
    #expect(s.setEnabled(op: "sigmoid", false) && s.setEnabled(op: "spektrafilm", true))
    let (canvas, thumbnail) = try await tests.compare(s)
    #expect(tests.difference(canvas, thumbnail) < 0.005)
    #expect(tests.difference(canvas, tests.values(try #require(plain.render()))) > 0.02)
  }

  /// the data an edit names: its pack's hash and its table's
  private func recorded(_ s: EditSession) -> [Double?] {
    s.sync()
    return ["pack_hash", "lut_hash"].map { s.get(op: "spektrafilm", field: $0) }
  }

  // spektrafilm.c, _stamp_lut_hash(): an edit names the data it was made with
  // from the user's first change on, with whatever control it is
  @Test(.enabled(if: isInstalled, "the film data pack is not installed"), arguments: ["film_hash", "paper_hash", "grain_amount"])
  func anEditNamesTheDataItWasMadeWith(field: String) throws {
    let pack = try #require(Self.found.linked)
    let s = try #require(Fixture.engine.open(path: Fixture.raw))
    // on is no change of a setting, as in darktable
    #expect(s.setEnabled(op: "spektrafilm", true))
    #expect(recorded(s) == [0, 0])
    let before = s.history.count
    let value = field == "grain_amount" ? 0.4 : Double(try #require(pack.stocks.first { $0.stock == "kodak_2302" }).hash)
    #expect(s.set(op: "spektrafilm", field: field, value: value))
    let named = recorded(s)
    // this pack has no hash of its own: its table's stands for it
    #expect(named == [0, 0x565f4ec4])
    // in the change itself, which is one step
    #expect(s.history.count <= before + 1)
  }

  // an edit that names data, there or not, keeps its record: it is what the
  // right pack is found by
  @Test(.enabled(if: isInstalled, "the film data pack is not installed"))
  func theRecordIsNeverOverwritten() throws {
    #expect(Self.found.linked?.state == .ok)
    for (pack, table) in [(0x1234_5678, 0), (0, 0x1234_5678), (0x1234_5678, 0x9abc)] as [(Double, Double)] {
      let s = try #require(Fixture.engine.open(path: Fixture.raw))
      #expect(s.set(op: "spektrafilm", field: "pack_hash", value: pack))
      #expect(s.set(op: "spektrafilm", field: "lut_hash", value: table))
      let was = recorded(s)
      #expect(was == [pack, table])
      #expect(s.set(op: "spektrafilm", field: "grain_amount", value: 0.4))
      #expect(recorded(s) == was)
    }
  }

  // in a process of its own, with a pack that has a hash of its own. another
  // one installed by hand is the default from then on
  @Test(.enabled(if: isInstalled, "the film data pack is not installed"))
  func anotherDefaultPackLeavesTheEditAlone() async throws {
    await #expect(processExitsWith: .success) {
      let config = URL(filePath: StartupTests.configDirectory()), files = FileManager.default
      let data = config.appending(path: "darktable/spektrafilm"), own = data.appending(path: "packs/aabbccdd")
      let installed = SpektrafilmPackTests.installed
      try files.createDirectory(at: own, withIntermediateDirectories: true)
      let text = try String(contentsOf: installed.appending(path: "pack.json"), encoding: .utf8)
      try ("{\"pack_hash\": \"aabbccdd\", " + text.dropFirst()).write(to: own.appending(path: "pack.json"), atomically: true, encoding: .utf8)
      for part in ["profiles", "spectra_lut.f32"] {
        try files.createSymbolicLink(at: own.appending(path: part), withDestinationURL: installed.appending(path: part))
      }
      let raw = config.appending(path: "a.cr2")
      try files.copyItem(at: Fixture.repo.appending(path: "src/tests/integration/images/mire1.cr2"), to: raw)
      let engine = try await Engine.start(root: Fixture.repo.appending(path: "build").path, configDirectory: config.path,
                                          library: ":memory:")
      do {
        let s = try #require(engine.open(path: raw.path))
        #expect(s.set(op: "spektrafilm", field: "grain_amount", value: 0.4) && s.save())
      }
      for part in ["pack.json", "profiles", "spectra_lut.f32"] {
        try files.createSymbolicLink(at: data.appending(path: part), withDestinationURL: installed.appending(path: part))
      }
      #expect(engine.spektrafilmPack()?.directory == data.path)
      let s = try #require(engine.open(path: raw.path))
      let pack = UInt32(s.get(op: "spektrafilm", field: "pack_hash") ?? 0)
      let table = UInt32(s.get(op: "spektrafilm", field: "lut_hash") ?? 0)
      #expect(pack == 0xaabbccdd && table == 0x565f4ec4)
      let found = engine.spektrafilmPack(pack: pack, table: table)
      #expect(found?.state == .ok && found?.directory == own.path)
    }
  }

  // it is not parsed anew for each photo, but what is shown is what is there.
  // in a process of its own, with a pack that can be changed
  @Test(.enabled(if: isInstalled, "the film data pack is not installed"))
  func aPackIsReadAgainAfterAFileChanges() async throws {
    await #expect(processExitsWith: .success) {
      let config = URL(filePath: StartupTests.configDirectory()), files = FileManager.default
      let data = config.appending(path: "darktable/spektrafilm"), profiles = data.appending(path: "profiles")
      let installed = SpektrafilmPackTests.installed
      try files.createDirectory(at: profiles, withIntermediateDirectories: true)
      for part in ["pack.json", "spectra_lut.f32"] {
        try files.createSymbolicLink(at: data.appending(path: part), withDestinationURL: installed.appending(path: part))
      }
      let trix = profiles.appending(path: "kodak_trix.json"), doublex = profiles.appending(path: "kodak_doublex.json")
      for file in [trix, doublex] {
        try files.copyItem(at: installed.appending(path: "profiles/" + file.lastPathComponent), to: file)
      }
      let engine = try await Engine.start(root: Fixture.repo.appending(path: "build").path, configDirectory: config.path,
                                          library: ":memory:")
      func names() -> [String: String] {
        Dictionary(uniqueKeysWithValues: (engine.spektrafilmPack()?.stocks ?? []).map { ($0.stock, $0.name) })
      }
      let first = names()
      #expect(Set(first.keys) == ["kodak_trix", "kodak_doublex"] && names() == first)

      // in place, to the same length and with the time it had
      let before = try files.attributesOfItem(atPath: trix.path)[.modificationDate] as! Date
      let text = try String(contentsOf: trix, encoding: .utf8)
      let changed = text.replacing("Tri-X", with: "Tri-Y")
      #expect(changed != text)
      let file = try FileHandle(forWritingTo: trix)
      try file.write(contentsOf: Data(changed.utf8))
      try file.close()
      try files.setAttributes([.modificationDate: before], ofItemAtPath: trix.path)
      #expect(names()["kodak_trix"] == first["kodak_trix"]?.replacing("Tri-X", with: "Tri-Y"))

      try files.removeItem(at: doublex)
      #expect(Set(names().keys) == ["kodak_trix"])
      // found, but nothing in it loads
      try Data("{}".utf8).write(to: trix)
      #expect(engine.spektrafilmPack()?.state == .unreadable)
      try Data(text.utf8).write(to: trix)
      try files.copyItem(at: installed.appending(path: "profiles/kodak_doublex.json"), to: doublex)
      #expect(names() == first && engine.spektrafilmPack()?.state == .ok)
    }
  }
}
