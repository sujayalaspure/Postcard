import Foundation
import GRDB
import TLEModels

/// Read-only access to the library (`LibraryQuerying`), on its own read-only connections.
/// Safe to use while another process (the app) writes, thanks to WAL.
public final class LibraryQueries: LibraryQuerying, Sendable {
    /// Maximum rows `readOnlySQL` returns regardless of the requested limit.
    public static let maxSQLRows = 1000

    private let pool: DatabasePool
    /// Keeps the WAL side files (`-wal`, `-shm`) alive when this process had to create them.
    /// It never writes.
    private let sideFileKeeper: DatabaseQueue?
    var readPool: DatabasePool { pool }

    /// Opens an existing database read-only. Throws if the file does not exist.
    public init(url: URL) throws {
        var config = Configuration()
        config.readonly = true
        config.busyMode = .timeout(10)
        config.prepareDatabase { db in
            try db.execute(sql: """
                PRAGMA cache_size = -32000;
                PRAGMA temp_store = MEMORY;
                PRAGMA mmap_size = 268435456;
                """)
        }
        do {
            pool = try DatabasePool(path: url.path, configuration: config)
            sideFileKeeper = nil
        } catch let error as DatabaseError where error.resultCode == .SQLITE_CANTOPEN
                    && FileManager.default.fileExists(atPath: url.path) {
            // A read-only connection can't open a WAL database whose `-shm` file is missing (e.g.
            // after the database was copied or restored and no other process has it open). A plain
            // connection creates the side files; holding it open keeps them until we're done.
            var keeperConfig = Configuration()
            keeperConfig.busyMode = .timeout(10)
            let keeper = try DatabaseQueue(path: url.path, configuration: keeperConfig)
            try keeper.read { _ = try Int.fetchOne($0, sql: "SELECT count(*) FROM sqlite_master") }
            pool = try DatabasePool(path: url.path, configuration: config)
            sideFileKeeper = keeper
        }
    }

    // MARK: listPlaces

    public func listPlaces(year: Int?, month: Int?, nameContains: String?) throws -> [PlaceSummary] {
        var clauses: [String] = []
        var args: [(any DatabaseValueConvertible)?] = []
        if let month, !(1...12).contains(month) { throw LibraryQueryError.invalidArgument("month must be 1...12") }
        switch (year, month) {
        case let (y?, m?): clauses.append("p.month = ?"); args.append(String(format: "%04d-%02d", y, m))
        case let (y?, nil): clauses.append("p.month LIKE ?"); args.append(String(format: "%04d-%%", y))
        case let (nil, m?): clauses.append("substr(p.month, 6, 2) = ?"); args.append(String(format: "%02d", m))
        default: break
        }
        if let s = nameContains?.trimmingCharacters(in: .whitespaces), !s.isEmpty {
            let escaped = s.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
            clauses.append("(p.name LIKE ? ESCAPE '\\' OR p.country LIKE ? ESCAPE '\\')")
            args += ["%\(escaped)%", "%\(escaped)%"]
        }
        let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        return try pool.read { db in
            try Row.fetchAll(db, sql: placeSummarySelect + whereSQL + " ORDER BY p.month, p.first_captured, p.id",
                             arguments: StatementArguments(args)).map(placeSummary(from:))
        }
    }

    // MARK: searchMedia

    public func searchMedia(_ query: MediaQuery) throws -> [MediaSummary] {
        let limit = min(max(query.limit, 1), MediaQuery.maxLimit)
        var clauses: [String] = []
        var args: [(any DatabaseValueConvertible)?] = []
        if let id = query.placeID { clauses.append("m.place_id = ?"); args.append(id) }
        if let from = query.dateFrom { clauses.append("m.captured_local >= ?"); args.append(from.isoString) }
        if let to = query.dateTo { clauses.append("m.captured_local <= ?"); args.append(to.isoString) }
        if let kind = query.kind { clauses.append("m.kind = ?"); args.append(kind.rawValue) }
        if let src = query.gpsSource { clauses.append("m.gps_source = ?"); args.append(src.rawValue) }

        var center: Coordinate?
        var radius = 0.0
        if query.near != nil || query.radiusKm != nil {
            guard let near = query.near, let r = query.radiusKm, r > 0, r.isFinite else {
                throw LibraryQueryError.invalidArgument("near requires a positive radiusKm")
            }
            guard (-90...90).contains(near.latitude), (-180...180).contains(near.longitude) else {
                throw LibraryQueryError.invalidArgument("near is not a valid coordinate")
            }
            center = near; radius = r
            clauses.append("m.lat IS NOT NULL AND m.lon IS NOT NULL")
            let dLat = r / 111.195
            clauses.append("m.lat BETWEEN ? AND ?")
            args += [max(-90, near.latitude - dLat), min(90, near.latitude + dLat)]
            let cosLat = cos(near.latitude * .pi / 180)
            let dLon = cosLat < 1e-6 ? 360 : r / (111.195 * cosLat)
            if dLon < 180 {
                var lo = near.longitude - dLon, hi = near.longitude + dLon
                if lo < -180 {
                    clauses.append("(m.lon >= ? OR m.lon <= ?)"); lo += 360; args += [lo, hi]
                } else if hi > 180 {
                    hi -= 360; clauses.append("(m.lon >= ? OR m.lon <= ?)"); args += [lo, hi]
                } else {
                    clauses.append("m.lon BETWEEN ? AND ?"); args += [lo, hi]
                }
            }
        }
        let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let order = " ORDER BY m.captured_local IS NULL, m.captured_local, m.path"
        return try pool.read { db in
            guard let center else {
                return try Row.fetchAll(db, sql: "SELECT \(mediaSummaryColumns) FROM media m" + whereSQL + order + " LIMIT \(limit)",
                                        arguments: StatementArguments(args)).map(mediaSummary(from:))
            }
            var out: [MediaSummary] = []
            let cursor = try Row.fetchCursor(db, sql: "SELECT \(mediaSummaryColumns) FROM media m" + whereSQL + order,
                                             arguments: StatementArguments(args))
            while let row = try cursor.next() {
                let lat: Double = row["lat"], lon: Double = row["lon"]
                if Geo.haversineKm(center.latitude, center.longitude, lat, lon) <= radius {
                    out.append(mediaSummary(from: row))
                    if out.count == limit { break }
                }
            }
            return out
        }
    }

    // MARK: timeline / summary / detail

    public func timeline(from: LocalDateTime, to: LocalDateTime) throws -> [TimelineStop] {
        let places = try pool.read { db in
            try Row.fetchAll(db, sql: placeSummarySelect + """
                 WHERE EXISTS (SELECT 1 FROM media m WHERE m.place_id = p.id
                               AND m.captured_local >= ? AND m.captured_local <= ?)
                 ORDER BY p.first_captured IS NULL, p.first_captured, p.id
                """, arguments: [from.isoString, to.isoString]).map(placeSummary(from:))
        }
        var stops: [TimelineStop] = []
        var prev: PlaceSummary?
        for p in places {
            let d = prev.map { Geo.haversineKm($0.latitude, $0.longitude, p.latitude, p.longitude) }
            stops.append(TimelineStop(place: p, distanceFromPreviousKm: d))
            prev = p
        }
        return stops
    }

    /// Counts: `photoCount` / `videoCount` are all media captured in the year (local time),
    /// `locatedMediaCount` those with coordinates, `busiestMonth` the month with most located media.
    /// `kmTravelled` is the sum of distances between the year's places in `first_captured` order.
    public func yearSummary(year: Int) throws -> YearSummary {
        let monthLike = String(format: "%04d-%%", year)
        let from = String(format: "%04d-01-01T00:00:00", year), to = String(format: "%04d-12-31T23:59:59", year)
        return try pool.read { db in
            let places = try Row.fetchAll(db, sql: """
                SELECT lat, lon, country FROM places WHERE month LIKE ? ORDER BY first_captured IS NULL, first_captured, id
                """, arguments: [monthLike])
            var km = 0.0
            var prev: (Double, Double)?
            var countries = Set<String>()
            for r in places {
                let lat: Double = r["lat"], lon: Double = r["lon"]
                if let p = prev { km += Geo.haversineKm(p.0, p.1, lat, lon) }
                prev = (lat, lon)
                if let c: String = r["country"], !c.isEmpty { countries.insert(c) }
            }
            let monthRows = try Row.fetchAll(db, sql: """
                SELECT substr(captured_local, 1, 7) AS mo,
                       COALESCE(SUM(kind = 'photo'), 0) AS ph,
                       COALESCE(SUM(kind = 'video'), 0) AS vi,
                       COALESCE(SUM(lat IS NOT NULL AND lon IS NOT NULL), 0) AS loc
                FROM media WHERE captured_local >= ? AND captured_local <= ?
                GROUP BY mo
                """, arguments: [from, to])
            var photoCount = 0, videoCount = 0, locatedCount = 0
            var busiest: String?
            var busiestLoc = 0
            for r in monthRows {
                let mo: String = r[0]
                let ph: Int = r[1]
                let vi: Int = r[2]
                let loc: Int = r[3]
                photoCount += ph
                videoCount += vi
                locatedCount += loc
                if loc > 0 && (loc > busiestLoc || (loc == busiestLoc && (busiest == nil || mo < busiest!))) {
                    busiestLoc = loc
                    busiest = mo
                }
            }
            return YearSummary(year: year, placeCount: places.count, countries: countries.sorted(),
                               kmTravelled: km, busiestMonth: busiest, photoCount: photoCount,
                               videoCount: videoCount, locatedMediaCount: locatedCount)
        }
    }

    public func mediaDetail(path: String) throws -> MediaDetail? {
        try pool.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT \(mediaSummaryColumns) FROM media m WHERE m.path = ?",
                                             arguments: [path]) else { return nil }
            let media = mediaSummary(from: row)
            var place: PlaceSummary?
            if let pid = media.placeID,
               let prow = try Row.fetchOne(db, sql: placeSummarySelect + " WHERE p.id = ?", arguments: [pid]) {
                place = placeSummary(from: prow)
            }
            return MediaDetail(media: media, place: place)
        }
    }

    public func libraryStatus() throws -> LibraryStatus {
        struct Raw { var path: String; var volume: String?; var lastScan: String?; var count: Int }
        let (version, raws, total, located, placeCount, lastScan) = try pool.read { db in
            let version = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
            let raws = try Row.fetchAll(db, sql: """
                SELECT f.path, f.volume_name, f.last_scan_at, (SELECT COUNT(*) FROM media m WHERE m.folder_id = f.id) AS n
                FROM folders f ORDER BY f.path
                """).map { Raw(path: $0["path"], volume: $0["volume_name"], lastScan: $0["last_scan_at"], count: $0["n"]) }
            let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM media") ?? 0
            let located = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM media WHERE lat IS NOT NULL AND lon IS NOT NULL") ?? 0
            let places = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM places") ?? 0
            let last = try String.fetchOne(db, sql: "SELECT MAX(last_scan_at) FROM folders")
            return (version, raws, total, located, places, last)
        }
        let fm = FileManager.default
        let folders = raws.map {
            FolderStatus(path: $0.path, volumeName: $0.volume, isOnline: fm.fileExists(atPath: $0.path),
                         lastScanAt: $0.lastScan, mediaCount: $0.count)
        }
        return LibraryStatus(schemaVersion: version, folders: folders, totalMedia: total, locatedMedia: located,
                             placeCount: placeCount, lastScanAt: lastScan)
    }

    // MARK: readOnlySQL

    public func readOnlySQL(_ sql: String, limit: Int) throws -> SQLResult {
        let cleaned = try Self.validateSingleSelect(sql)
        let limit = min(max(limit, 1), Self.maxSQLRows)
        do {
            return try pool.read { db in
                let statement = try db.makeStatement(sql: cleaned)
                guard statement.isReadonly else { throw LibraryQueryError.notReadOnly("statement is not read-only") }
                let cursor = try Row.fetchCursor(statement)
                var columns: [String] = statement.columnNames
                var rows: [[String?]] = []
                var truncated = false
                while let row = try cursor.next() {
                    if rows.count == limit { truncated = true; break }
                    if columns.isEmpty { columns = Array(row.columnNames) }
                    rows.append(row.databaseValues.map(Self.render))
                }
                return SQLResult(columns: columns, rows: rows, truncated: truncated)
            }
        } catch let e as LibraryQueryError {
            throw e
        } catch let e as DatabaseError {
            if e.resultCode == .SQLITE_READONLY || e.resultCode == .SQLITE_AUTH {
                throw LibraryQueryError.notReadOnly(e.message ?? "not read-only")
            }
            throw LibraryQueryError.invalidArgument(e.message ?? "SQL error")
        }
    }

    private static func render(_ v: DatabaseValue) -> String? {
        switch v.storage {
        case .null: return nil
        case .int64(let i): return String(i)
        case .double(let d): return String(d)
        case .string(let s): return s
        case .blob(let b): return "<blob \(b.count) bytes>"
        }
    }

    /// Accepts exactly one statement beginning with SELECT or WITH. Returns it without a trailing `;`.
    static func validateSingleSelect(_ sql: String) throws -> String {
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        func startsWithKeyword(_ k: String) -> Bool {
            guard lower.hasPrefix(k) else { return false }
            let rest = lower.dropFirst(k.count).first
            return rest == nil || !(rest!.isLetter || rest!.isNumber || rest! == "_")
        }
        guard startsWithKeyword("select") || startsWithKeyword("with") else {
            throw LibraryQueryError.notReadOnly("only a single SELECT (or WITH ... SELECT) statement is allowed")
        }
        // Scan for a statement separator outside of quotes and comments.
        let chars = Array(trimmed)
        var i = 0
        var end = chars.count
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "'", "\"", "`":
                i += 1
                while i < chars.count {
                    if chars[i] == c { if i + 1 < chars.count, chars[i + 1] == c { i += 1 } else { break } }
                    i += 1
                }
            case "[":
                while i < chars.count, chars[i] != "]" { i += 1 }
            case "-" where i + 1 < chars.count && chars[i + 1] == "-":
                while i < chars.count, chars[i] != "\n" { i += 1 }
            case "/" where i + 1 < chars.count && chars[i + 1] == "*":
                i += 2
                while i + 1 < chars.count, !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i += 1
            case ";":
                let tail = String(chars[(i + 1)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty { throw LibraryQueryError.notReadOnly("multiple statements are not allowed") }
                end = i
                i = chars.count
            default: break
            }
            i += 1
        }
        return String(chars[0..<end])
    }

    // MARK: schema

    public func schemaDocument() -> String {
        if let url = Bundle.module.url(forResource: "SCHEMA", withExtension: "md"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return "Schema document unavailable. Run `PRAGMA table_info(media)` style queries via query_sql instead."
    }
}
