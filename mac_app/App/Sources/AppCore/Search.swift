// Global search (⌘F): places, trips, dates and folders from one query.

import Foundation
import TLEModels

public enum SearchResult: Identifiable, Sendable, Hashable {
    /// All months of one named place are grouped; `places` is sorted newest first.
    case place(name: String, country: String?, places: [PlaceSummary])
    case trip(Trip)
    /// A year and optional month ("Dec 2024", "2024").
    case month(year: Int?, month: Int?, placeCount: Int, mediaCount: Int)
    /// A specific day and the places with photos that day.
    case day(LocalDateTime, places: [PlaceSummary])
    /// A folder (by name) and the places of the photos inside it.
    case folder(path: String, placeIDs: Set<Int64>, mediaCount: Int)

    public var id: String {
        switch self {
        case .place(let name, _, let places): "place:\(name):\(places.first?.id ?? 0)"
        case .trip(let trip): "trip:\(trip.id)"
        case .month(let y, let m, _, _): "month:\(y ?? 0)-\(m ?? 0)"
        case .day(let d, _): "day:\(d.dayKey)"
        case .folder(let path, _, _): "folder:\(path)"
        }
    }

    public enum Kind: String, CaseIterable, Sendable { case dates = "Dates", places = "Places", trips = "Trips", folders = "Folders" }

    public var kind: Kind {
        switch self {
        case .place: .places
        case .trip: .trips
        case .month, .day: .dates
        case .folder: .folders
        }
    }
}

/// Folder → places index built from media paths (see `AppModel.loadFolderIndex`).
public struct FolderIndexEntry: Sendable, Hashable {
    public var path: String
    public var name: String
    public var lowercasedName: String
    public var placeIDs: Set<Int64>
    public var mediaCount: Int

    public init(path: String, name: String, placeIDs: Set<Int64>, mediaCount: Int) {
        self.path = path
        self.name = name
        self.lowercasedName = name.lowercased()
        self.placeIDs = placeIDs
        self.mediaCount = mediaCount
    }
}

public enum SearchEngine {
    public static let maxPerKind = 8

    public static func search(_ raw: String, places: [PlaceSummary], trips: [Trip],
                              folders: [FolderIndexEntry], placeNotes: [Int64: String] = [:]) -> [SearchResult] {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let q = query.lowercased()
        var results: [SearchResult] = []

        // Dates
        if let date = DateQuery.parse(query) {
            switch date {
            case .day(let day):
                let hits = places.filter { p in
                    guard let first = p.firstCaptured.flatMap(LocalDateTime.init(isoString:)),
                          let last = p.lastCaptured.flatMap(LocalDateTime.init(isoString:)) else { return false }
                    return first.dayKey <= day.dayKey && day.dayKey <= last.dayKey
                }
                results.append(.day(day, places: hits))
                results.append(contentsOf: monthResult(year: day.year, month: day.month, places: places))
            case .month(let year, let month):
                results.append(contentsOf: monthResult(year: year, month: month, places: places))
            }
        }

        // Places, grouped by name (each place row is one month)
        var groups: [String: [PlaceSummary]] = [:]
        for p in places {
            guard let name = p.name, !name.isEmpty else { continue }
            if name.lowercased().contains(q) || (p.country?.lowercased().contains(q) ?? false)
                || (placeNotes[p.id]?.lowercased().contains(q) ?? false) {
                groups[name, default: []].append(p)
            }
        }
        let placeResults = groups
            .map { name, list -> (String, [PlaceSummary], Int, Bool) in
                let sorted = list.sorted { $0.month > $1.month }
                return (name, sorted, list.reduce(0) { $0 + $1.mediaCount }, name.lowercased().hasPrefix(q))
            }
            .sorted { ($0.3 ? 0 : 1, -$0.2) < ($1.3 ? 0 : 1, -$1.2) }
            .prefix(maxPerKind)
            .map { SearchResult.place(name: $0.0, country: $0.1.first?.country, places: $0.1) }
        results.append(contentsOf: placeResults)

        // Trips: name, dates, or any place on the route
        let names = places.reduce(into: [Int64: String]()) { $0[$1.id] = $1.name?.lowercased() }
        let tripHits = trips.filter { trip in
            if trip.name?.lowercased().contains(q) == true { return true }
            if trip.note?.lowercased().contains(q) == true { return true }
            if trip.dateRangeTitle.lowercased().contains(q) { return true }
            return trip.stops.contains { names[$0.placeID]?.contains(q) == true }
        }
        results.append(contentsOf: tripHits.reversed().prefix(maxPerKind).map(SearchResult.trip))

        // Folders by name
        let folderHits = folders
            .filter { $0.lowercasedName.contains(q) }
            .sorted { ($0.lowercasedName.hasPrefix(q) ? 0 : 1, -$0.mediaCount) < ($1.lowercasedName.hasPrefix(q) ? 0 : 1, -$1.mediaCount) }
            .prefix(maxPerKind)
            .map { SearchResult.folder(path: $0.path, placeIDs: $0.placeIDs, mediaCount: $0.mediaCount) }
        results.append(contentsOf: folderHits)
        return results
    }

    private static func monthResult(year: Int?, month: Int?, places: [PlaceSummary]) -> [SearchResult] {
        let filter = PlaceFilter(years: year.map { [$0] } ?? [], months: month.map { [$0] } ?? [])
        let hits = places.filter { filter.matches(month: $0.month) }
        return [.month(year: year, month: month, placeCount: hits.count, mediaCount: hits.reduce(0) { $0 + $1.mediaCount })]
    }
}

/// Parses "Dec 2024", "December 2024", "2024-12", "12/2024", "2024", "Mar", "2 Nov 2024",
/// "2024-11-02", "Nov 2 2024".
public enum DateQuery: Equatable, Sendable {
    case month(year: Int?, month: Int?)
    case day(LocalDateTime)

    public static func parse(_ text: String) -> DateQuery? {
        let tokens = text.lowercased()
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: { " /-.".contains($0) })
            .map(String.init)
        guard !tokens.isEmpty, tokens.count <= 3 else { return nil }
        var year: Int?, month: Int?, day: Int?
        var numbers: [Int] = []
        for token in tokens {
            if let n = Int(token) {
                if token.count == 4, (1990...2100).contains(n) { guard year == nil else { return nil }; year = n }
                else { numbers.append(n) }
            } else if let m = monthNumber(token) {
                guard month == nil else { return nil }
                month = m
            } else {
                return nil
            }
        }
        // Numeric month/day: "2024-12" -> month 12; "2024-11-02" / "2 11 2024" -> day + month.
        if month == nil, let first = numbers.first {
            if numbers.count == 1, year != nil, (1...12).contains(first) { month = first; numbers = [] }
            else if numbers.count == 2, year != nil {
                // year-month-day order when the year came first, else day-month.
                let yearFirst = tokens.first.flatMap { Int($0) } == year
                let (m, d) = yearFirst ? (numbers[0], numbers[1]) : (numbers[1], numbers[0])
                guard (1...12).contains(m) else { return nil }
                month = m; day = d; numbers = []
            }
        }
        if let d = numbers.first, numbers.count == 1, month != nil { day = d; numbers = [] }
        guard numbers.isEmpty, year != nil || month != nil else { return nil }
        if let day, let month, let year {
            guard let date = LocalDateTime(validating: year, month, day) else { return nil }
            return .day(date)
        }
        guard day == nil else { return nil }
        return .month(year: year, month: month)
    }

    private static let monthTables: [(long: [String], short: [String])] = {
        let locales: [Locale] = [.autoupdatingCurrent, Locale(identifier: "en_US_POSIX")]
        return locales.map { locale in
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            let long = calendar.monthSymbols.map { $0.lowercased() }
            let short = calendar.shortMonthSymbols.map {
                $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            }
            return (long, short)
        }
    }()

    static func monthNumber(_ token: String) -> Int? {
        guard token.count >= 3 else { return nil }
        for table in monthTables {
            for (i, name) in table.long.enumerated() where name.hasPrefix(token) { return i + 1 }
            for (i, short) in table.short.enumerated() {
                // "sept" matches "sep", but place names like "junagadh" don't match "jun".
                if token.hasPrefix(short), token.count <= short.count + 1 { return i + 1 }
            }
        }
        return nil
    }
}
