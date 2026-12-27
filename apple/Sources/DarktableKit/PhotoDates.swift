import Foundation

/// a year the library has photos of, by what their cameras' clocks showed, and
/// its months
public struct PhotoYear: Identifiable, Equatable, Sendable {
  public struct Month: Identifiable, Equatable, Sendable {
    public let year: Int
    /// 1 to 12
    public let month: Int
    public let count: Int

    public var id: Int { month }
    public var source: PhotoSource { .month(year: year, month: month) }
  }
  public let year: Int
  /// those with photos, the latest first
  public let months: [Month]

  public var id: Int { year }
  public var count: Int { months.reduce(0) { $0 + $1.count } }
  public var source: PhotoSource { .year(year) }

  /// of months in order
  static func years(of months: [Month]) -> [PhotoYear] {
    months.chunked { $0.year == $1.year }.map { PhotoYear(year: $0[0].year, months: $0) }
  }

  /// "December", as it stands alone; with its year, as in "December 2026"
  public static func name(ofMonth month: Int, in year: Int? = nil, locale: Locale = .current) -> String {
    // the photos' years are this calendar's, whichever the user's is
    var calendar = Calendar(identifier: .gregorian)
    (calendar.locale, calendar.timeZone) = (locale, .gmt)
    guard let year else { return calendar.standaloneMonthSymbols[month - 1] }
    guard let date = calendar.date(from: DateComponents(year: year, month: month)) else { return "" }
    return date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt).year().month(.wide))
  }
}

private extension Array {
  /// runs of neighbors that belong together
  func chunked(by belong: (Element, Element) -> Bool) -> [[Element]] {
    reduce(into: []) { runs, next in
      if let last = runs.last?.last, belong(last, next) { runs[runs.count - 1].append(next) } else { runs.append([next]) }
    }
  }
}

extension LibraryBrowser {
  /// the rows of Date as they show, from the top
  public var dateRows: [PhotoSource] {
    years.flatMap { [$0.source] + (openYears.contains($0.year) ? $0.months.map(\.source) : []) }
  }

  /// nil: no year or month, or one that does not show
  public func dateRow(of source: PhotoSource) -> (year: Int, tree: TreeRow<PhotoSource>)? {
    guard dateRows.contains(source) else { return nil }
    switch source {
    case .year(let year):
      return (year, TreeRow(canOpen: true, isOpen: openYears.contains(year), parent: nil, first: years.first { $0.year == year }?.months.first?.source))
    case .month(let year, _):
      return (year, TreeRow(canOpen: false, isOpen: false, parent: .year(year), first: nil))
    default: return nil
    }
  }
}
