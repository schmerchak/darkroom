import CDTEngine
import Foundation

/// spektrafilm's data pack: the film and print stocks it simulates, which
/// the module's params name by hash. darktable's module builds its film
/// and paper menus from the pack in GTK code; what those menus set, and
/// how a hash resolves to a stock, is restated here from spektrafilm.c
public struct SpektrafilmPack: Decodable, Sendable, Hashable {
  public enum State: String, Decodable, Sendable {
    case ok
    /// a pack renders, but not the one the edit was made with
    case substitute
    /// none is installed
    case none
    /// one is installed and none of its profiles loads
    case unreadable
  }

  public struct Stock: Decodable, Sendable, Hashable, Identifiable {
    /// the profile's file name, which params hash
    public let stock: String
    public let name: String
    public let hash: UInt32
    /// a paper (or print film), not a camera film
    public let printing: Bool
    /// slide or reversal film, viewed directly
    public let positive: Bool
    /// black and white
    public let bw: Bool
    /// the paper the film is meant to be printed on, or ""
    public let targetPrint: String
    /// minutes it is characterized at; empty for a single development
    public let developmentTimes: [Double]

    public var id: String { "\(printing ? "paper" : "film").\(stock)" }

    public init(stock: String, name: String, hash: UInt32, printing: Bool, positive: Bool, bw: Bool,
                targetPrint: String, developmentTimes: [Double]) {
      self.stock = stock
      self.name = name
      self.hash = hash
      self.printing = printing
      self.positive = positive
      self.bw = bw
      self.targetPrint = targetPrint
      self.developmentTimes = developmentTimes
    }

    enum CodingKeys: String, CodingKey {
      case stock, name, hash, printing, positive, bw
      case targetPrint = "target_print", developmentTimes = "development_times"
    }

    /// there is a development time to choose
    public var offersDevelopment: Bool { developmentTimes.count > 1 }

    /// the time 0 stands for: the middle of the family, floor-middle when
    /// even (spektrafilm.c _development_default())
    public var developmentDefault: Double {
      offersDevelopment ? developmentTimes[(developmentTimes.count - 1) / 2] : 0
    }

    /// the time a development_min value renders at: the nearest the stock
    /// has, 0 being its default (spektra_sim.c sf_profile_load())
    public func development(at minutes: Double) -> Double {
      guard offersDevelopment else { return 0 }
      guard minutes > 0 else { return developmentDefault }
      return developmentTimes.min { abs($0 - minutes) < abs($1 - minutes) } ?? developmentDefault
    }
  }

  public let state: State
  /// the pack's folder, or for none where one is installed by hand
  public let directory: String
  /// the default spectral table's id, "irradiance_xy_tc@0.3.3"
  public let table: String
  /// in the menus' order: by name, numbers compared as numbers
  public let stocks: [Stock]
  /// each stock's lightest and darkest tone, by its hash: read apart, as
  /// they take longer (Engine.spektrafilmTones()). empty until then
  public var tones: [UInt32: StockTones] = [:]

  public init(state: State, directory: String, table: String, stocks: [Stock]) {
    self.state = state
    self.directory = directory
    self.table = table
    self.stocks = stocks.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(state: try c.decode(State.self, forKey: .state),
              directory: try c.decode(String.self, forKey: .directory),
              table: try c.decode(String.self, forKey: .table),
              stocks: try c.decode([Stock].self, forKey: .stocks))
  }

  enum CodingKeys: String, CodingKey { case state, directory, table, stocks }

  /// something renders
  public var usable: Bool { state == .ok || state == .substitute }

  /// spektrafilm's release the pack was made from, from its table's id
  public var version: String? {
    table.split(separator: "@").last.flatMap { $0 == Substring(table) ? nil : String($0) }
  }

  public struct Group: Sendable, Hashable, Identifiable {
    public let title: String
    public let stocks: [Stock]
    public var id: String { title }
  }

  /// the films by kind, as darktable's film menu sections them (gui_update)
  public var filmGroups: [Group] {
    let kinds: [(positive: Bool, bw: Bool, title: String)] = [
      (false, false, "Color negative"), (false, true, "Black and white negative"),
      (true, false, "Color slide"), (true, true, "Black and white slide"),
    ]
    return kinds.compactMap { kind in
      let stocks = stocks.filter { !$0.printing && $0.positive == kind.positive && $0.bw == kind.bw }
      return stocks.isEmpty ? nil : Group(title: kind.title, stocks: stocks)
    }
  }

  public var paperGroups: [Group] {
    [(false, "Color"), (true, "Black and white")].compactMap { bw, title in
      let stocks = stocks.filter { $0.printing && $0.bw == bw }
      return stocks.isEmpty ? nil : Group(title: title, stocks: stocks)
    }
  }

  private func stock(_ hash: Double?, printing: Bool) -> Stock? {
    guard let hash = hash?.integer(as: UInt32.self), hash > 0 else { return nil }
    return stocks.first { $0.hash == hash && $0.printing == printing }
  }

  /// the film an edit renders with: the one it names, or for none or one
  /// the pack lacks, Kodak Gold 200 or another of the kind scan_film
  /// expects (spektrafilm.c _current_film_entry(), _fallback_film())
  public func film(_ values: [String: Double]) -> Stock? {
    if let named = stock(values["film_hash"], printing: false) { return named }
    let scan = (values["scan_film"] ?? 0) != 0
    let films = stocks.filter { !$0.printing }
    let kind = films.filter { $0.positive == scan }
    let gold = films.first { $0.stock == "kodak_gold_200" }
    if let gold, gold.positive == scan { return gold }
    return kind.first { !$0.bw } ?? kind.first ?? gold ?? films.first
  }

  /// the paper "automatic" prints on: the film's target, else the first of
  /// the same channel model, else the first (spektrafilm.c _auto_paper_entry())
  public func autoPaper(for film: Stock?) -> Stock? {
    let papers = stocks.filter(\.printing)
    if let target = film?.targetPrint, !target.isEmpty, let hit = papers.first(where: { $0.stock == target }) {
      return hit
    }
    if let film, let same = papers.first(where: { $0.bw == film.bw }) { return same }
    return papers.first
  }

  /// the paper printed on, nil while the film is scanned
  /// (spektrafilm.c _effective_paper_entry())
  public func paper(_ values: [String: Double]) -> Stock? {
    guard (values["scan_film"] ?? 0) == 0 else { return nil }
    return stock(values["paper_hash"], printing: true) ?? autoPaper(for: film(values))
  }

  /// the paper menu's entries besides the papers: darktable's "none (scan
  /// the film)" and "auto"
  public enum PaperChoice: Hashable, Sendable {
    case scan
    case automatic
    case stock(UInt32)
  }

  public func paperChoice(_ values: [String: Double]) -> PaperChoice {
    if (values["scan_film"] ?? 0) != 0 { return .scan }
    let hash = values["paper_hash"]?.integer(as: UInt32.self) ?? 0
    return hash > 0 ? .stock(hash) : .automatic
  }

  /// the settings choosing a film changes (spektrafilm.c _film_changed()).
  /// its development time is the new film's own; a slide is scanned, and
  /// a negative after a slide printed; between negatives scanning is the
  /// user's choice and stays
  public func choose(film new: Stock, _ values: [String: Double]) -> [String: Double] {
    var edits: [String: Double] = ["film_hash": Double(new.hash), "development_min": new.developmentDefault]
    let previous = film(values)
    let scanning = (values["scan_film"] ?? 0) != 0
    if (new.positive || previous == nil || previous!.positive) && scanning != new.positive {
      let scan: Double = new.positive ? 1 : 0
      edits["scan_film"] = scan
      // as upstream's scan-for-print mode: a slide scans washed out without
      edits["scan_black_correction"] = scan
      edits["scan_white_correction"] = scan
    }
    // the automatic paper can move with the film, and its time with it
    if (values["paper_hash"] ?? 0) == 0 {
      let after = values.merging(edits) { $1 }
      edits["print_development_min"] = paper(after)?.developmentDefault ?? 0
    }
    return edits
  }

  /// the settings choosing in the paper menu changes
  /// (spektrafilm.c _paper_changed())
  public func choose(paper choice: PaperChoice, _ values: [String: Double]) -> [String: Double] {
    var edits: [String: Double]
    switch choice {
    case .scan: edits = ["scan_film": 1, "paper_hash": 0]
    case .automatic: edits = ["scan_film": 0, "paper_hash": 0]
    case .stock(let hash): edits = ["scan_film": 0, "paper_hash": Double(hash)]
    }
    edits["print_development_min"] = paper(values.merging(edits) { $1 })?.developmentDefault ?? 0
    return edits
  }
}

extension SpektrafilmPack {
  /// the film an edit starts with when spektrafilm is first turned on
  /// (the user's choice; darktable's own default is the first color
  /// negative, Kodak Gold 200): Kodak Double-X 5222 at its own
  /// development, printed on its own print stock, Kodak Print Film 2302
  public static let defaultFilmStock = "kodak_doublex"

  /// the settings that put an untouched edit on the default film. a stock
  /// is named by its hash alone and 0 means the film's own development
  /// and paper, so this needs no pack: one downloaded later renders it
  public static func defaultFilm(hash: (String) -> UInt32) -> [String: Double] {
    ["film_hash": Double(hash(defaultFilmStock))]
  }
}

/// film formats, which set the frame's long edge: grain, halation and the
/// other effects are sized on the film (spektrafilm.c _format_presets)
public struct FilmFormat: Sendable, Hashable, Identifiable {
  public let label: String
  public let millimeters: Double
  public var id: String { label }

  public static let still: [FilmFormat] = [
    .init(label: "Half-frame", millimeters: 24), .init(label: "35mm", millimeters: 36),
    .init(label: "6×6", millimeters: 56), .init(label: "6×7", millimeters: 69),
    .init(label: "6×9", millimeters: 84), .init(label: "4×5", millimeters: 120),
    .init(label: "8×10", millimeters: 244),
  ]
  public static let cine: [FilmFormat] = [
    .init(label: "Super 8", millimeters: 5.79), .init(label: "16mm", millimeters: 10.26),
    .init(label: "Super 16", millimeters: 12.52), .init(label: "Super 35", millimeters: 24.89),
    .init(label: "VistaVision", millimeters: 37.72), .init(label: "65mm 5-perf", millimeters: 52.63),
    .init(label: "IMAX 15-perf", millimeters: 69.6),
  ]

  /// the preset a frame size is, as spektrafilm.c _format_mm_to_preset()
  /// matches it; nil for a custom size
  public static func preset(for millimeters: Double) -> FilmFormat? {
    (still + cine).first { abs($0.millimeters - millimeters) < 0.01 }
  }
}

extension Engine {
  /// spektrafilm's data pack for an edit naming these, or with zeros the
  /// one a new edit uses. it parses every profile: tens of ms
  public func spektrafilmPack(pack: UInt32 = 0, table: UInt32 = 0, upsampling: UInt32 = 0) -> SpektrafilmPack? {
    guard let json = dte_spektrafilm_pack_json(pack, table, upsampling) else { return nil }
    defer { dte_free(json) }
    return try? JSONDecoder().decode(SpektrafilmPack.self, from: Data(bytes: json, count: strlen(json)))
  }

  /// the hash film_hash and paper_hash name a stock by, from its profile's
  /// file name. it needs no pack
  public static func spektrafilmStockHash(_ stock: String) -> UInt32 {
    dte_spektrafilm_stock_hash(stock)
  }

  /// download the pack an edit naming these asks for, in the background.
  /// false if one is already running
  @discardableResult
  public func downloadSpektrafilmPack(pack: UInt32 = 0, table: UInt32 = 0, upsampling: UInt32 = 0) -> Bool {
    dte_spektrafilm_download(pack, table, upsampling) == 0
  }

  public enum DownloadState: Sendable, Equatable {
    case idle
    case running(message: String, progress: Double)
    case done
    case failed(String)
  }

  public var spektrafilmDownload: DownloadState {
    var message = [CChar](repeating: 0, count: 256)
    var progress = 0.0
    let state = dte_spektrafilm_download_status(&message, Int32(message.count), &progress)
    let text = String(cString: message)
    switch Int(state) {
    case Int(DTE_SPEKTRAFILM_FETCH_RUNNING): return .running(message: text, progress: progress)
    case Int(DTE_SPEKTRAFILM_FETCH_DONE): return .done
    case Int(DTE_SPEKTRAFILM_FETCH_FAILED): return .failed(text)
    default: return .idle
    }
  }
}
