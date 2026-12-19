import Foundation
import GRDB
import TLEModels

extension LibraryStore {
    private static let chunk = 500

    private static func record(from row: Row) -> MediaRecord {
        let kind = MediaKind(rawValue: row["kind"]) ?? .photo
        let file = MediaFile(path: row["path"], size: row["size"], mtime: row["mtime"], kind: kind)
        var meta = ExtractedMetadata()
        if let lat: Double = row["lat"], let lon: Double = row["lon"] {
            meta.coordinate = Coordinate(latitude: lat, longitude: lon)
        }
        meta.gpsSource = (row["gps_source"] as String?).flatMap(GPSSource.init(rawValue:))
        meta.captured = (row["captured_local"] as String?).flatMap(LocalDateTime.init(isoString:))
        meta.utcOffsetMinutes = row["utc_offset_min"]
        meta.dateSource = (row["date_source"] as String?).flatMap(DateSource.init(rawValue:))
        meta.cameraModel = row["camera_model"]
        meta.durationSec = row["duration_sec"]
        let overridden = (row["location_overridden"] as Int64? ?? 0) != 0
        var manualCoord: Coordinate?
        if let mLat: Double = row["manual_lat"], let mLon: Double = row["manual_lon"] {
            manualCoord = Coordinate(latitude: mLat, longitude: mLon)
        }
        return MediaRecord(file: file, metadata: meta, extractorVersion: row["extractor_version"],
                           locationOverridden: overridden, manualCoordinate: manualCoord)
    }

    private static let recordColumns = """
        path, kind, size, mtime, lat, lon, gps_source, captured_local, utc_offset_min, date_source, camera_model, duration_sec, extractor_version, location_overridden, manual_lat, manual_lon
        """

    // MARK: Reads

    /// `path -> (size, mtime, extractor_version)` for every cached file under `folder`.
    /// One indexed range scan on `media.path`, selecting only the cache-key columns.
    public func cacheKeys(underFolder folder: String) throws -> [String: CacheKey] {
        let r = pathRange(under: folder)
        return try pool.read { db in
            var result: [String: CacheKey] = [:]
            let cursor = try Row.fetchCursor(db, sql: """
                SELECT path, size, mtime, extractor_version FROM media WHERE path >= ? AND path < ?
                """, arguments: [r.lower, r.upper])
            while let row = try cursor.next() {
                result[row["path"]] = CacheKey(size: row["size"], mtime: row["mtime"],
                                               extractorVersion: row["extractor_version"])
            }
            return result
        }
    }

    /// Cached records for exactly these paths (missing paths are omitted).
    public func records(paths: [String]) throws -> [MediaRecord] {
        try pool.read { db in
            var result: [MediaRecord] = []
            result.reserveCapacity(paths.count)
            for start in stride(from: 0, to: paths.count, by: Self.chunk) {
                let slice = paths[start..<min(start + Self.chunk, paths.count)]
                let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let rows = try Row.fetchAll(db, sql: "SELECT \(Self.recordColumns) FROM media WHERE path IN (\(marks))",
                                            arguments: StatementArguments(slice))
                for row in rows { result.append(Self.record(from: row)) }
            }
            return result
        }
    }

    /// All cached records below any of the folders (deduplicated when folders overlap), ordered by path.
    public func allRecords(underFolders folders: [String]) throws -> [MediaRecord] {
        try pool.read { db in
            var seen = Set<String>()
            var result: [MediaRecord] = []
            for folder in folders {
                let r = pathRange(under: folder)
                let cursor = try Row.fetchCursor(db, sql: """
                    SELECT \(Self.recordColumns) FROM media WHERE path >= ? AND path < ? ORDER BY path
                    """, arguments: [r.lower, r.upper])
                while let row = try cursor.next() {
                    let rec = Self.record(from: row)
                    if seen.insert(rec.file.path).inserted { result.append(rec) }
                }
            }
            return result.sorted { $0.file.path < $1.file.path }
        }
    }

    // MARK: Writes

    /// Inserts or updates records in a single transaction (call with batches of about 500).
    /// The folder is created if it was not registered yet. An updated row loses its `place_id`
    /// until the next `replacePlaces`.
    public func upsertMedia(_ records: [MediaRecord], folderPath: String) throws {
        guard !records.isEmpty else { return }
        let folder = normalizedFolderPath(folderPath)
        try pool.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO folders (path, added_at) VALUES (?, ?)",
                           arguments: [folder, Timestamps.iso(Date())])
            let folderID = try Int64.fetchOne(db, sql: "SELECT id FROM folders WHERE path = ?", arguments: [folder])!
            let st = try db.cachedStatement(sql: """
                INSERT INTO media (folder_id, path, kind, size, mtime, lat, lon, captured_at, captured_local,
                                   utc_offset_min, date_source, gps_source, camera_model, duration_sec, extractor_version)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(path) DO UPDATE SET
                  folder_id = excluded.folder_id, kind = excluded.kind, size = excluded.size, mtime = excluded.mtime,
                  lat = excluded.lat, lon = excluded.lon, captured_at = excluded.captured_at,
                  captured_local = excluded.captured_local, utc_offset_min = excluded.utc_offset_min,
                  date_source = excluded.date_source, gps_source = excluded.gps_source,
                  camera_model = COALESCE(excluded.camera_model, media.camera_model),
                  duration_sec = COALESCE(excluded.duration_sec, media.duration_sec),
                  extractor_version = excluded.extractor_version, place_id = NULL,
                  aspect = CASE WHEN media.size = excluded.size AND media.mtime = excluded.mtime THEN media.aspect END
                """)
            for r in records {
                let m = r.metadata
                let args: [(any DatabaseValueConvertible)?] = [
                    folderID, r.file.path, r.file.kind.rawValue, r.file.size, r.file.mtime,
                    m.coordinate?.latitude, m.coordinate?.longitude,
                    m.captured?.isoString(utcOffsetMinutes: m.utcOffsetMinutes), m.captured?.isoString,
                    m.utcOffsetMinutes, m.dateSource?.rawValue, m.gpsSource?.rawValue,
                    m.cameraModel, m.durationSec, r.extractorVersion,
                ]
                try st.execute(arguments: StatementArguments(args))
            }
        }
    }

    /// Deletes cached rows below `folder` whose path is not in `present` (the set of paths the
    /// scan just found). Returns how many rows were removed; place stats are refreshed.
    @discardableResult
    public func removeMedia(missingFrom present: Set<String>, underFolder folder: String) throws -> Int {
        let r = pathRange(under: folder)
        return try pool.write { db in
            let cached = try String.fetchAll(db, sql: "SELECT path FROM media WHERE path >= ? AND path < ?",
                                             arguments: [r.lower, r.upper])
            let gone = cached.filter { !present.contains($0) }
            return try Self.deleteMedia(db, paths: gone)
        }
    }

    /// Deletes the given paths. Returns how many were removed.
    @discardableResult
    public func removeMedia(paths: [String]) throws -> Int {
        try pool.write { db in
            try Self.deleteMedia(db, paths: paths)
        }
    }

    private static func deleteMedia(_ db: Database, paths: [String]) throws -> Int {
        guard !paths.isEmpty else { return 0 }
        var removed = 0
        for start in stride(from: 0, to: paths.count, by: Self.chunk) {
            let slice = paths[start..<min(start + Self.chunk, paths.count)]
            let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
            try db.execute(sql: "DELETE FROM media WHERE path IN (\(marks))",
                           arguments: StatementArguments(slice))
            removed += db.changesCount
        }
        try refreshPlaceStats(db)
        return removed
    }
}
