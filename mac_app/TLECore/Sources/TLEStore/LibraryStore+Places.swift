import Foundation
import GRDB
import TLEModels

/// How far (km) an old named place may be from a rebuilt place, in the same month, for its name
/// to carry over (same rule as `python_code/lib/merge.py`).
public let placeNameCarryKm = 3.0

extension LibraryStore {
    private struct OldPlace {
        var clusterID: String, month: String, lat: Double, lon: Double
        var name: String?, country: String?, manual: Bool
    }

    /// Rebuilds the `places` table from `places`, in one transaction.
    ///
    /// - Sets `media.place_id` for every path in each place's `mediaPaths`.
    /// - Stores `inferred` coordinates on those media rows (`gps_source = 'inferred'`).
    /// - Carries name, country and `name_is_manual` from the old place with the same
    ///   `(cluster_id, month)`, else from the nearest old *named* place in the same month within
    ///   3 km.
    /// - Computes `media_count`, `first_captured`, `last_captured` from the media rows.
    ///
    /// Note: media rows previously marked `inferred` but absent from `inferred` keep their old
    /// coordinates; callers should treat `gps_source == .inferred` records as having no real GPS
    /// when recomputing inference.
    /// Returns the number of names carried over.
    @discardableResult
    public func replacePlaces(_ places: [PlaceRecord], inferred: [String: Coordinate] = [:]) throws -> Int {
        let payloads = inferred.mapValues { (coordinate: $0, anchorPath: String?.none, deltaSec: Int?.none) }
        return try replacePlacesImpl(places, inferred: payloads)
    }

    @discardableResult
    public func replacePlaces(_ places: [PlaceRecord], inferredDetails: [String: InferredLocation]) throws -> Int {
        let payloads = inferredDetails.mapValues {
            (coordinate: $0.coordinate, anchorPath: String?.some($0.anchorPath), deltaSec: Int?.some($0.deltaSec))
        }
        return try replacePlacesImpl(places, inferred: payloads)
    }

    private func replacePlacesImpl(
        _ places: [PlaceRecord],
        inferred: [String: (coordinate: Coordinate, anchorPath: String?, deltaSec: Int?)]
    ) throws -> Int {
        try pool.write { db in
            let old = try Row.fetchAll(db, sql: """
                SELECT cluster_id, month, lat, lon, name, country, name_is_manual FROM places
                """).map { OldPlace(clusterID: $0["cluster_id"], month: $0["month"], lat: $0["lat"], lon: $0["lon"],
                                    name: $0["name"], country: $0["country"],
                                    manual: ($0["name_is_manual"] as Int64) != 0) }
            var byKey: [String: OldPlace] = [:]
            var namedByMonth: [String: [OldPlace]] = [:]
            for o in old {
                byKey[o.clusterID + "\u{0}" + o.month] = o
                if o.name != nil { namedByMonth[o.month, default: []].append(o) }
            }

            try db.execute(sql: "UPDATE media SET place_id = NULL WHERE place_id IS NOT NULL")
            try db.execute(sql: "DELETE FROM places")

            let insert = try db.cachedStatement(sql: """
                INSERT INTO places (cluster_id, month, lat, lon, name, country, name_is_manual,
                                    media_count, photo_count, video_count, first_captured, last_captured)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?, ?)
                """)
            var carried = 0

            for p in places {
                var carry: OldPlace? = byKey[p.clusterID + "\u{0}" + p.month]
                if carry == nil {
                    var best: (km: Double, place: OldPlace)?
                    for o in namedByMonth[p.month] ?? [] {
                        let d = Geo.haversineKm(p.center.latitude, p.center.longitude, o.lat, o.lon)
                        if d <= placeNameCarryKm, best == nil || d < best!.km { best = (d, o) }
                    }
                    carry = best?.place
                }
                if carry?.name != nil { carried += 1 }
                try insert.execute(arguments: [
                    p.clusterID, p.month, p.center.latitude, p.center.longitude,
                    carry?.name, carry?.country, (carry?.manual ?? false) ? 1 : 0,
                    p.mediaPaths.count, p.firstCaptured?.isoString, p.lastCaptured?.isoString,
                ])
                let placeID = db.lastInsertedRowID
                for start in stride(from: 0, to: p.mediaPaths.count, by: 500) {
                    let slice = p.mediaPaths[start..<min(start + 500, p.mediaPaths.count)]
                    let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
                    var args: [(any DatabaseValueConvertible)?] = [placeID]
                    args.reserveCapacity(1 + slice.count)
                    for path in slice { args.append(path) }
                    try db.execute(sql: "UPDATE media SET place_id = ? WHERE path IN (\(marks))",
                                   arguments: StatementArguments(args))
                }
            }

            if !inferred.isEmpty {
                let anchorPaths = Array(Set(inferred.values.compactMap(\.anchorPath)))
                var anchorIDByPath: [String: Int64] = [:]
                for start in stride(from: 0, to: anchorPaths.count, by: 500) {
                    let slice = Array(anchorPaths[start..<min(start + 500, anchorPaths.count)])
                    let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
                    for row in try Row.fetchAll(db, sql: "SELECT id, path FROM media WHERE path IN (\(marks))",
                                                arguments: StatementArguments(slice)) {
                        anchorIDByPath[row["path"]] = row["id"]
                    }
                }

                if inferred.count <= 16 {
                    let st = try db.cachedStatement(sql: """
                        UPDATE media
                        SET lat = ?, lon = ?, gps_source = 'inferred',
                            inferred_anchor_id = ?, inferred_delta_sec = ?
                        WHERE path = ? AND location_overridden = 0
                        """)
                    for (path, info) in inferred {
                        let anchorID = info.anchorPath.flatMap { anchorIDByPath[$0] }
                        try st.execute(arguments: [info.coordinate.latitude, info.coordinate.longitude,
                                                   anchorID, info.deltaSec, path])
                    }
                } else {
                    try db.execute(sql: """
                        CREATE TEMP TABLE _tle_inferred (
                            path TEXT NOT NULL, lat REAL NOT NULL, lon REAL NOT NULL,
                            anchor_id INTEGER, delta_sec INTEGER
                        )
                        """)
                    let pairs = Array(inferred)
                    for start in stride(from: 0, to: pairs.count, by: 200) {
                        let slice = pairs[start..<min(start + 200, pairs.count)]
                        let values = Array(repeating: "(?, ?, ?, ?, ?)", count: slice.count).joined(separator: ",")
                        var args: [(any DatabaseValueConvertible)?] = []
                        args.reserveCapacity(slice.count * 5)
                        for (path, info) in slice {
                            args.append(path)
                            args.append(info.coordinate.latitude)
                            args.append(info.coordinate.longitude)
                            args.append(info.anchorPath.flatMap { anchorIDByPath[$0] })
                            args.append(info.deltaSec)
                        }
                        try db.execute(sql: """
                            INSERT INTO _tle_inferred (path, lat, lon, anchor_id, delta_sec) VALUES \(values)
                            """, arguments: StatementArguments(args))
                    }
                    try db.execute(sql: """
                        UPDATE media
                        SET lat = i.lat, lon = i.lon, gps_source = 'inferred',
                            inferred_anchor_id = i.anchor_id, inferred_delta_sec = i.delta_sec
                        FROM _tle_inferred AS i
                        WHERE media.path = i.path AND media.location_overridden = 0
                        """)
                    try db.execute(sql: "DROP TABLE _tle_inferred")
                }
            }

            try Self.refreshPlaceStats(db)
            return carried
        }
    }

    /// Known place names/countries keyed by `(clusterID, lat, lon, name, country, nameIsManual)`
    /// without scanning media counts or opening a second `DatabasePool`.
    public func knownPlaceNames() throws -> [(clusterID: String, lat: Double, lon: Double, name: String, country: String?, nameIsManual: Bool)] {
        try pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT cluster_id, lat, lon, name, country, name_is_manual
                FROM places
                WHERE name IS NOT NULL AND name != ''
                """).map {
                    (clusterID: $0[0], lat: $0[1], lon: $0[2], name: $0[3], country: $0[4], nameIsManual: ($0[5] as Int64) != 0)
                }
        }
    }

    /// Lightweight place list `(id, clusterID, month, lat, lon)` for name-hint matching.
    public func allPlaceCoordinates() throws -> [(id: Int64, clusterID: String, month: String, lat: Double, lon: Double)] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT id, cluster_id, month, lat, lon FROM places").map {
                (id: $0[0], clusterID: $0[1], month: $0[2], lat: $0[3], lon: $0[4])
            }
        }
    }

    /// Applies a batch of name updates inside one SQLite write transaction.
    public func applyPlaceNameHints(
        _ hints: [(id: Int64, name: String, country: String?, manual: Bool)]
    ) throws -> Int {
        guard !hints.isEmpty else { return 0 }
        return try pool.write { db in
            var named = 0
            let renameSt = try db.cachedStatement(sql: "UPDATE places SET name = ?, name_is_manual = 1 WHERE id = ?")
            for h in hints {
                if h.manual {
                    try renameSt.execute(arguments: [h.name, h.id])
                    if db.changesCount > 0 { named += 1 }
                    if let c = h.country { _ = try Self.writeGeocodedName(db, id: h.id, name: h.name, country: c) }
                } else {
                    if try Self.writeGeocodedName(db, id: h.id, name: h.name, country: h.country) { named += 1 }
                }
            }
            return named
        }
    }

    /// Sets a user-chosen name (`name_is_manual = 1`). Returns false if no such place.
    @discardableResult
    public func renamePlace(id: Int64, name: String) throws -> Bool {
        try pool.write { db in
            try db.execute(sql: "UPDATE places SET name = ?, name_is_manual = 1 WHERE id = ?", arguments: [name, id])
            return db.changesCount > 0
        }
    }

    /// Sets a geocoder-provided name/country. Never overwrites a manual name (a manual place only
    /// gets its country filled in when it had none). Returns true if the name was written.
    @discardableResult
    public func setPlaceName(id: Int64, name: String?, country: String?) throws -> Bool {
        try pool.write { db in
            try Self.writeGeocodedName(db, id: id, name: name, country: country)
        }
    }

    /// Sets a geocoder-provided name/country only if `(cluster_id, month)` still identifies the
    /// same place within `maxShiftKm` of `near`. Guards against `replacePlaces` reassigning
    /// integer row `id`s while geocoding is in flight.
    @discardableResult
    public func setPlaceName(
        clusterID: String,
        month: String,
        near coordinate: Coordinate? = nil,
        maxShiftKm: Double = 10.0,
        name: String?,
        country: String?
    ) throws -> Bool {
        try pool.write { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT id, lat, lon FROM places WHERE cluster_id = ? AND month = ?
                """, arguments: [clusterID, month]) else {
                return false
            }
            if let coordinate {
                let lat: Double = row["lat"], lon: Double = row["lon"]
                if Geo.haversineKm(coordinate.latitude, coordinate.longitude, lat, lon) > maxShiftKm {
                    return false
                }
            }
            let id: Int64 = row["id"]
            return try Self.writeGeocodedName(db, id: id, name: name, country: country)
        }
    }

    /// Clears geocoder-assigned names (`name_is_manual = 0`) so they can be looked up again.
    /// Manual names are preserved. Returns the number of places cleared.
    @discardableResult
    public func clearAutomaticPlaceNames() throws -> Int {
        try pool.write { db in
            try db.execute(sql: """
                UPDATE places SET name = NULL, country = NULL
                WHERE name_is_manual = 0 AND (name IS NOT NULL OR country IS NOT NULL)
                """)
            return db.changesCount
        }
    }

    private static func writeGeocodedName(_ db: Database, id: Int64, name: String?, country: String?) throws -> Bool {
        try db.execute(sql: """
            UPDATE places SET name = ?, country = ? WHERE id = ? AND name_is_manual = 0
            """, arguments: [name, country, id])
        let wrote = db.changesCount > 0
        if !wrote, let country {
            try db.execute(sql: "UPDATE places SET country = ? WHERE id = ? AND country IS NULL",
                           arguments: [country, id])
        }
        return wrote
    }

    /// Places without a name yet (the geocoder's work list), oldest id first.
    public func unnamedPlaces() throws -> [PlaceSummary] {
        try pool.read { db in
            try Row.fetchAll(db, sql: placeSummarySelect + " WHERE p.name IS NULL ORDER BY p.id")
                .map(placeSummary(from:))
        }
    }
}
