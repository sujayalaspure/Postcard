// Turns the photo timeline into trips for drawing a travel map.
//
//   media in capture order ─► visits (consecutive items at the same place merged)
//                           ─► trips (a new trip starts after a gap longer than `gapHours`)
//
// Only trips with at least two distinct stops and at least 25 km of travel are kept: a weekend
// of photos around one city is not a route. Trips are never joined to each other, which is what keeps the map from becoming a
// web of lines between home and every destination.

import Foundation
import TLEModels
import TLEStore

public struct TripStop: Sendable, Hashable, Identifiable {
    public var id: String { "\(placeID)-\(arrived)" }
    public var placeID: Int64
    public var coordinate: Coordinate
    public var arrived: String      // local "YYYY-MM-DDTHH:MM:SS"
    public var left: String
    public var mediaCount: Int
}

public struct Trip: Sendable, Hashable, Identifiable {
    public var id: String { start }
    public var start: String {        // local ISO of the first visit
        didSet { dateRangeTitle = TripFormat.range(start, end) }
    }
    public var end: String {
        didSet { dateRangeTitle = TripFormat.range(start, end) }
    }
    public var stops: [TripStop] {
        didSet {
            placeIDs = Set(stops.map(\.placeID))
            mediaCount = stops.reduce(0) { $0 + $1.mediaCount }
            distanceKm = Self.computeDistanceKm(stops)
        }
    }
    public var colorIndex: Int
    /// User-given name (Trip card header), matched back after every rebuild.
    public var name: String?
    /// Trip journal note.
    public var note: String?
    /// Cover photo (absolute media path).
    public var coverPath: String?
    /// Index of the saved annotation (name/note/cover) attached to this trip, if any.
    public internal(set) var annotationIndex: Int?
    /// Photo folder of a trip the user created by hand; nil for detected trips.
    public internal(set) var folder: String?

    /// Precomputed derived properties (kept in sync on mutation).
    public private(set) var placeIDs: Set<Int64>
    public private(set) var mediaCount: Int
    /// e.g. "13 Mar – 13 Apr 2026"
    public private(set) var dateRangeTitle: String
    /// Total straight-line distance between consecutive stops, in km.
    public private(set) var distanceKm: Double

    public init(start: String, end: String, stops: [TripStop], colorIndex: Int,
                name: String? = nil, note: String? = nil, coverPath: String? = nil,
                annotationIndex: Int? = nil, folder: String? = nil) {
        self.start = start
        self.end = end
        self.stops = stops
        self.colorIndex = colorIndex
        self.name = name
        self.note = note
        self.coverPath = coverPath
        self.annotationIndex = annotationIndex
        self.folder = folder
        self.placeIDs = Set(stops.map(\.placeID))
        self.mediaCount = stops.reduce(0) { $0 + $1.mediaCount }
        self.dateRangeTitle = TripFormat.range(start, end)
        self.distanceKm = Self.computeDistanceKm(stops)
    }

    private static func computeDistanceKm(_ stops: [TripStop]) -> Double {
        guard stops.count > 1 else { return 0 }
        var total = 0.0
        for i in 1..<stops.count {
            total += haversineKm(stops[i - 1].coordinate, stops[i].coordinate)
        }
        return total
    }

    /// The name if set, else the date range.
    public var displayTitle: String { name ?? dateRangeTitle }

    public var coordinates: [Coordinate] { stops.map(\.coordinate) }
}

public enum TripBuilder {
    /// Default gap that ends a trip.
    public static let defaultGapHours = 36.0
    /// Trips shorter than this in total are local hops (e.g. across one city), not routes.
    public static let defaultMinDistanceKm = 25.0

    /// - Parameters:
    ///   - timeline: located media in capture order (`LibraryQueries.visitTimeline()`)
    ///   - places: all places, used for coordinates and the filter
    ///   - include: only places passing this test take part (e.g. the year/month filter)
    public static func build(timeline: [TimelinePoint], places: [PlaceSummary],
                             include: (PlaceSummary) -> Bool = { _ in true },
                             gapHours: Double = defaultGapHours,
                             minDistanceKm: Double = defaultMinDistanceKm) -> [Trip] {
        build(timeline: TimedPoint.parse(timeline), places: places, include: include,
              gapHours: gapHours, minDistanceKm: minDistanceKm)
    }

    /// Same as above with the timeline already parsed (`TimedPoint.parse`), so callers that
    /// build trips often (filter changes, the recap) don't re-parse 20k+ dates each time.
    public static func build(timeline: [TimedPoint], places: [PlaceSummary],
                             include: (PlaceSummary) -> Bool = { _ in true },
                             gapHours: Double = defaultGapHours,
                             minDistanceKm: Double = defaultMinDistanceKm,
                             minPlaces: Int = 2) -> [Trip] {
        let byID = Dictionary(uniqueKeysWithValues: places.filter(include).map { ($0.id, $0) })
        let gap = Int(gapHours * 3600)

        // 1. Visits: merge consecutive items at the same place.
        struct Visit {
            var placeID: Int64; var arrived: Int; var left: Int
            var arrivedISO: String; var leftISO: String; var count: Int
        }
        var visits: [Visit] = []
        for point in timeline {
            guard byID[point.placeID] != nil else { continue }
            if var last = visits.last, last.placeID == point.placeID, point.seconds - last.left <= gap {
                last.left = point.seconds
                last.leftISO = point.iso
                last.count += 1
                visits[visits.count - 1] = last
            } else {
                visits.append(Visit(placeID: point.placeID, arrived: point.seconds, left: point.seconds,
                                    arrivedISO: point.iso, leftISO: point.iso, count: 1))
            }
        }

        // 2. Trips: split on long gaps.
        var groups: [[Visit]] = []
        for visit in visits {
            if let last = groups.last?.last, visit.arrived - last.left <= gap {
                groups[groups.count - 1].append(visit)
            } else {
                groups.append([visit])
            }
        }

        // 3. Keep real journeys (2+ distinct places) and colour them in order.
        var trips: [Trip] = []
        for group in groups where Set(group.map(\.placeID)).count >= minPlaces {
            let stops = group.compactMap { v -> TripStop? in
                guard let p = byID[v.placeID] else { return nil }
                return TripStop(placeID: v.placeID, coordinate: Coordinate(latitude: p.latitude, longitude: p.longitude),
                                arrived: v.arrivedISO, left: v.leftISO, mediaCount: v.count)
            }
            guard let first = stops.first, let last = stops.last else { continue }
            let trip = Trip(start: first.arrived, end: last.left, stops: stops, colorIndex: trips.count)
            guard trip.distanceKm >= minDistanceKm else { continue }
            trips.append(trip)
        }
        return trips
    }

    /// Trips the user created (saved names with a folder): the located photos inside that folder
    /// taken between the saved dates, as one trip. A trip with no matching photos is kept, empty,
    /// so it stays visible in the list.
    public static func manual(_ names: [TripName], timeline: [TimedPoint], places: [PlaceSummary],
                              include: (PlaceSummary) -> Bool = { _ in true }) -> [Trip] {
        let manualEntries = names.enumerated().compactMap { index, saved -> (Int, TripName, String)? in
            guard let folder = saved.folder else { return nil }
            return (index, saved, folder.hasSuffix("/") ? folder : folder + "/")
        }
        guard !manualEntries.isEmpty else { return [] }
        let includedPlaces = places.filter(include)
        var trips: [Trip] = []
        trips.reserveCapacity(manualEntries.count)
        for (index, saved, prefix) in manualEntries {
            let points = timeline.filter { $0.path.hasPrefix(prefix) && $0.iso >= saved.start && $0.iso <= saved.end }
            var trip = build(timeline: points, places: includedPlaces, include: { _ in true },
                             gapHours: 1_000_000, minDistanceKm: 0, minPlaces: 1).first
                ?? Trip(start: saved.start, end: saved.end, stops: [], colorIndex: 0)
            trip.name = saved.name.isEmpty ? nil : saved.name
            trip.note = (saved.note ?? "").isEmpty ? nil : saved.note
            trip.coverPath = saved.coverPath
            trip.annotationIndex = index
            trip.folder = saved.folder
            trips.append(trip)
        }
        return trips
    }

    /// Detected trips plus the user's own: a detected trip overlapping one of the user's is
    /// dropped (the user's wins). Sorted by start and recoloured in order.
    public static func merge(detected: [Trip], manual: [Trip]) -> [Trip] {
        var all = detected.filter { d in !manual.contains { TripNameMatcher.overlaps($0, d) } } + manual
        all.sort { $0.start < $1.start }
        for i in all.indices { all[i].colorIndex = i }
        return all
    }
}

/// A timeline point with its local time parsed to seconds (naive, no timezone).
public struct TimedPoint: Sendable, Hashable {
    public var placeID: Int64
    public var seconds: Int
    public var iso: String      // "YYYY-MM-DDTHH:MM:SS"
    public var path: String = ""

    /// Parses capture times with plain arithmetic (no Calendar), skipping malformed ones.
    public static func parse(_ timeline: [TimelinePoint]) -> [TimedPoint] {
        var result: [TimedPoint] = []
        result.reserveCapacity(timeline.count)
        for point in timeline {
            guard let seconds = naiveSeconds(point.capturedLocal) else { continue }
            result.append(TimedPoint(placeID: point.placeID, seconds: seconds, iso: String(point.capturedLocal.prefix(19)), path: point.path))
        }
        return result
    }

    /// Seconds since 1970 for "YYYY-MM-DDTHH:MM:SS" read as UTC, or nil when malformed.
    static func naiveSeconds(_ s: String) -> Int? {
        var utf8 = s.utf8.makeIterator()
        var fields = [0, 0, 0, 0, 0, 0]
        var index = 0, digits = 0
        while let c = utf8.next(), index < 6 {
            if c >= 48 && c <= 57 {
                fields[index] = fields[index] * 10 + Int(c - 48)
                digits += 1
            } else if digits > 0 {
                index += 1
                digits = 0
            } else {
                return nil
            }
        }
        if digits > 0 { index += 1 }
        guard index == 6 else { return nil }
        let (y, m, d) = (fields[0], fields[1], fields[2])
        guard (1...12).contains(m), (1...31).contains(d), fields[3] < 24, fields[4] < 60, fields[5] <= 60 else { return nil }
        // Days from civil date (Howard Hinnant's algorithm).
        let yy = m <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        return days * 86_400 + fields[3] * 3600 + fields[4] * 60 + min(fields[5], 59)
    }
}

enum TripFormat {
    private static let shortMonthSymbols: [String] = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .autoupdatingCurrent
        return calendar.shortStandaloneMonthSymbols
    }()

    static func range(_ start: String, _ end: String) -> String {
        guard let a = LocalDateTime(isoString: start), let b = LocalDateTime(isoString: end) else { return start }
        let months = shortMonthSymbols
        let left = "\(a.day) \(months[a.month - 1])"
        if a.dayKey == b.dayKey { return "\(left) \(a.year)" }
        if a.year == b.year { return "\(left) – \(b.day) \(months[b.month - 1]) \(b.year)" }
        return "\(left) \(a.year) – \(b.day) \(months[b.month - 1]) \(b.year)"
    }
}

func haversineKm(_ a: Coordinate, _ b: Coordinate) -> Double {
    let r = 6371.0088
    let p1 = a.latitude * .pi / 180, p2 = b.latitude * .pi / 180
    let dp = p2 - p1, dl = (b.longitude - a.longitude) * .pi / 180
    let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
    return 2 * r * asin(min(1, sqrt(h)))
}

/// A saved trip name. Trips are derived from the timeline, so names are anchored to the trip's
/// dates and re-attached to whichever rebuilt trip overlaps those dates the most.
public struct TripName: Codable, Sendable, Hashable {
    public var start: String     // local ISO, as Trip.start
    public var end: String
    public var name: String      // "" when the trip only has a note or cover
    public var note: String?
    public var coverPath: String?
    /// Set for a trip the user created: its dates are fixed and its photos come from this folder.
    public var folder: String?

    public init(start: String, end: String, name: String, note: String? = nil, coverPath: String? = nil,
                folder: String? = nil) {
        self.start = start
        self.end = end
        self.name = name
        self.note = note
        self.coverPath = coverPath
        self.folder = folder
    }

    public var isEmpty: Bool { folder == nil && name.isEmpty && (note ?? "").isEmpty && coverPath == nil }

    public static let settingsKey = "trip_names"

    private enum CodingKeys: String, CodingKey { case start, end, name, note, coverPath, folder }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decode(String.self, forKey: .start)
        end = try c.decode(String.self, forKey: .end)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        coverPath = try? c.decodeIfPresent(String.self, forKey: .coverPath)
        folder = try? c.decodeIfPresent(String.self, forKey: .folder)
    }
}

enum TripNameMatcher {
    static func overlaps(_ a: Trip, _ trip: Trip) -> Bool {
        guard let s0 = LocalDateTime(isoString: a.start)?.naiveSecondsSince1970,
              let e0 = LocalDateTime(isoString: a.end)?.naiveSecondsSince1970,
              let s1 = LocalDateTime(isoString: trip.start)?.naiveSecondsSince1970,
              let e1 = LocalDateTime(isoString: trip.end)?.naiveSecondsSince1970 else { return false }
        return min(e0, e1) >= max(s0, s1)
    }

    /// Assigns saved names to trips: each name goes to the trip with the largest time overlap
    /// (ties: closest start). A trip gets at most one name.
    static func apply(_ names: [TripName], to trips: inout [Trip]) {
        guard !names.isEmpty, !trips.isEmpty else { return }
        let tripBounds: [(start: Int, end: Int)?] = trips.map { trip in
            guard let s = LocalDateTime(isoString: trip.start)?.naiveSecondsSince1970,
                  let e = LocalDateTime(isoString: trip.end)?.naiveSecondsSince1970 else { return nil }
            return (s, e)
        }
        var taken = Set<Int>()
        for (savedIndex, saved) in names.enumerated() where saved.folder == nil {
            guard let s0 = LocalDateTime(isoString: saved.start)?.naiveSecondsSince1970,
                  let e0 = LocalDateTime(isoString: saved.end)?.naiveSecondsSince1970 else { continue }
            var best: (index: Int, overlap: Int, startGap: Int)?
            for i in trips.indices where !taken.contains(i) {
                guard let (s1, e1) = tripBounds[i] else { continue }
                let overlap = min(e0, e1) - max(s0, s1)
                guard overlap >= 0 else { continue }
                let gap = abs(s1 - s0)
                if best == nil || overlap > best!.overlap || (overlap == best!.overlap && gap < best!.startGap) {
                    best = (i, overlap, gap)
                }
            }
            if let best {
                trips[best.index].name = saved.name.isEmpty ? nil : saved.name
                trips[best.index].note = (saved.note ?? "").isEmpty ? nil : saved.note
                trips[best.index].coverPath = saved.coverPath
                trips[best.index].annotationIndex = savedIndex
                taken.insert(best.index)
            }
        }
    }
}
