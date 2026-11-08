// Everything the poster shows, computed once per year (off the main thread).

import AppCore
import Foundation
import TLEModels

struct TopPlace: Identifiable, Sendable, Hashable {
    var id: String
    var name: String
    var count: Int
}

struct TopTrip: Identifiable, Sendable, Hashable {
    var id: String
    var title: String
    var subtitle: String?
    var km: Double
}

struct PosterData: Sendable {
    var year: Int
    var places: [PlaceSummary]
    var trips: [Trip]
    var kmTravelled: Double
    var countries: [String]
    var distinctPlaceNames: Int
    var busiestMonth: Int?            // 1...12
    var photoCount: Int
    var videoCount: Int
    var monthCounts: [Int]            // 12 entries, located media per month
    var topPlaces: [TopPlace]
    var topTrips: [TopTrip]

    var placeCount: Int { places.count }
    var activeMonths: Int { monthCounts.filter { $0 > 0 }.count }
    var isEmpty: Bool { places.isEmpty }

    static func coordinateTitle(_ p: PlaceSummary) -> String {
        String(format: "%.2f, %.2f", p.latitude, p.longitude)
    }

    /// - Parameters:
    ///   - places: this year's places
    ///   - summary: the database's year summary (may be nil)
    ///   - trips: this year's trips (already built)
    ///   - tripNames: saved names by trip id
    static func build(year: Int, places: [PlaceSummary], summary: YearSummary?,
                      trips: [Trip], tripNames: [String: String]) -> PosterData {
        var trips = trips
        for i in trips.indices where trips[i].name == nil { trips[i].name = tripNames[trips[i].id] }

        // Located media per month.
        var months = [Int](repeating: 0, count: 12)
        for p in places {
            let parts = p.month.split(separator: "-").compactMap { Int($0) }
            if parts.count == 2, (1...12).contains(parts[1]) { months[parts[1] - 1] += p.mediaCount }
        }
        var busiest: Int?
        if let key = summary?.busiestMonth, let m = Int(key.split(separator: "-").last ?? ""), (1...12).contains(m) {
            busiest = m
        } else if let best = months.enumerated().max(by: { $0.element < $1.element }), best.element > 0 {
            busiest = best.offset + 1
        }

        // The same place appears once per month, so merge by name (or rounded coordinates).
        var merged: [String: TopPlace] = [:]
        for p in places {
            let trimmed = p.name?.trimmingCharacters(in: .whitespaces) ?? ""
            let key = trimmed.isEmpty ? String(format: "%.2f,%.2f", p.latitude, p.longitude) : trimmed.lowercased()
            let title = trimmed.isEmpty ? coordinateTitle(p) : trimmed
            merged[key, default: TopPlace(id: key, name: title, count: 0)].count += p.mediaCount
        }
        let topPlaces = merged.values.sorted { ($0.count, $1.name) > ($1.count, $0.name) }.prefix(5)

        let topTrips = trips.sorted { $0.distanceKm > $1.distanceKm }.prefix(5).map { trip in
            TopTrip(id: trip.id, title: trip.displayTitle,
                    subtitle: trip.name == nil ? nil : trip.dateRangeTitle, km: trip.distanceKm)
        }

        // Distance: the trips' own total; the database's figure only when no trips were found.
        let tripKm = trips.reduce(0) { $0 + $1.distanceKm }
        let km = trips.isEmpty ? (summary?.kmTravelled ?? 0) : tripKm

        let countries = summary?.countries
            ?? Array(Set(places.compactMap { $0.country }.filter { !$0.isEmpty })).sorted()
        return PosterData(
            year: year, places: places, trips: trips, kmTravelled: km,
            countries: countries,
            distinctPlaceNames: Set(places.compactMap { $0.name }.filter { !$0.isEmpty }).count,
            busiestMonth: busiest,
            photoCount: summary?.photoCount ?? places.reduce(0) { $0 + $1.photoCount },
            videoCount: summary?.videoCount ?? places.reduce(0) { $0 + $1.videoCount },
            monthCounts: months, topPlaces: Array(topPlaces), topTrips: Array(topTrips))
    }
}

enum RecapFormat {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .autoupdatingCurrent
        return calendar
    }()

    static func monthName(_ month: Int) -> String {
        guard (1...12).contains(month) else { return "" }
        return calendar.standaloneMonthSymbols[month - 1]
    }

    static func monthInitial(_ month: Int) -> String {
        guard (1...12).contains(month) else { return "" }
        return calendar.veryShortStandaloneMonthSymbols[month - 1]
    }

    static func count(_ n: Int) -> String { n.formatted(.number.grouping(.automatic)) }

    static func km(_ value: Double) -> String {
        if value >= 100_000 { return "\(Int((value / 1000).rounded()))k" }
        return Int(value.rounded()).formatted(.number.grouping(.automatic))
    }
}
