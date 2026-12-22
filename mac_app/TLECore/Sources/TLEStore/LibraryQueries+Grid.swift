// Paged media grid queries, year offsets, and FTS5 sync for Postcard V2.

import Foundation
import GRDB
import TLEModels

enum MediaGridQuery {
    private static let tokenSeparators = CharacterSet.whitespacesAndNewlines
        .union(.punctuationCharacters)
        .union(.symbols)

    static func ftsMatchExpression(for rawQuery: String) -> String? {
        let tokens = rawQuery
            .components(separatedBy: tokenSeparators)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        return tokens
            .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }
            .joined(separator: " ")
    }

    static func whereComponents(
        for filter: MediaGridFilter,
        includeQuery: Bool = true
    ) -> (clauses: [String], args: [(any DatabaseValueConvertible)?]) {
        var clauses: [String] = []
        var args: [(any DatabaseValueConvertible)?] = []

        if !filter.includeHidden {
            clauses.append("m.is_hidden = 0")
        }

        if let kind = filter.kind.mediaKind {
            clauses.append("m.kind = ?")
            args.append(kind.rawValue)
        }

        switch filter.gpsFilter {
        case .all:
            break
        case .realOnly:
            clauses.append("""
                ((m.location_overridden = 1 AND m.manual_lat IS NOT NULL AND m.manual_lon IS NOT NULL)
                 OR (m.location_overridden = 0 AND m.lat IS NOT NULL AND m.lon IS NOT NULL AND (m.gps_source IS NULL OR m.gps_source != 'inferred')))
                """)
        case .withInferred:
            clauses.append("""
                ((m.location_overridden = 1 AND m.manual_lat IS NOT NULL AND m.manual_lon IS NOT NULL)
                 OR (m.location_overridden = 0 AND m.lat IS NOT NULL AND m.lon IS NOT NULL))
                """)
        }

        if let placeID = filter.placeID {
            clauses.append("m.place_id = ?")
            args.append(placeID)
        }

        for id in filter.subjectIDs.sorted() {
            clauses.append("m.id IN (SELECT media_id FROM subject_media WHERE subject_id = ? AND state IN (\(SubjectMediaState.foundSQL)))")
            args.append(id)
        }

        if !filter.years.isEmpty {
            let yearStrings = filter.years.sorted().map { String(format: "%04d", $0) }
            let marks = Array(repeating: "?", count: yearStrings.count).joined(separator: ",")
            clauses.append("m.captured_local IS NOT NULL AND substr(m.captured_local, 1, 4) IN (\(marks))")
            for y in yearStrings { args.append(y) }
        }

        if !filter.months.isEmpty {
            let monthStrings = filter.months.sorted().map { String(format: "%02d", $0) }
            let marks = Array(repeating: "?", count: monthStrings.count).joined(separator: ",")
            clauses.append("m.captured_local IS NOT NULL AND substr(m.captured_local, 6, 2) IN (\(marks))")
            for m in monthStrings { args.append(m) }
        }

        if includeQuery,
           let rawQuery = filter.query?.trimmingCharacters(in: .whitespacesAndNewlines), !rawQuery.isEmpty {
            if let matchExpr = ftsMatchExpression(for: rawQuery) {
                clauses.append("m.id IN (SELECT media_id FROM media_fts WHERE media_fts MATCH ?)")
                args.append(matchExpr)
            } else {
                clauses.append("1 = 0")
            }
        }

        return (clauses, args)
    }

    static func fetchPage(
        _ db: Database,
        filter: MediaGridFilter,
        sort: MediaGridSort,
        limit: Int,
        offset: Int
    ) throws -> [MediaGridRow] {
        let safeLimit = max(0, limit)
        let safeOffset = max(0, offset)
        guard safeLimit > 0 else { return [] }

        let (clauses, args) = whereComponents(for: filter)
        let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let orderSQL: String
        switch sort {
        case .newestFirst:
            orderSQL = "ORDER BY m.captured_local IS NULL ASC, m.captured_local DESC, m.id DESC"
        case .oldestFirst:
            orderSQL = "ORDER BY m.captured_local IS NULL ASC, m.captured_local ASC, m.id ASC"
        }

        let sql = """
            SELECT \(gridColumns)
            FROM media m
            LEFT JOIN places p ON p.id = m.place_id
            \(whereSQL)
            \(orderSQL)
            LIMIT ? OFFSET ?
            """
        var allArgs = args
        allArgs.append(safeLimit)
        allArgs.append(safeOffset)
        return try Row.fetchAll(db, sql: sql, arguments: StatementArguments(allArgs)).map(gridRow(from:))
    }

    /// width / height of every item in grid order (0 = unknown), so a justified layout can place
    /// rows before their pages are loaded.
    static func aspects(_ db: Database, filter: MediaGridFilter, sort: MediaGridSort) throws -> [Float] {
        let (clauses, args) = whereComponents(for: filter)
        let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let orderSQL = sort == .newestFirst
            ? "ORDER BY m.captured_local IS NULL ASC, m.captured_local DESC, m.id DESC"
            : "ORDER BY m.captured_local IS NULL ASC, m.captured_local ASC, m.id ASC"
        let rows = try Row.fetchCursor(db, sql: "SELECT COALESCE(m.aspect, 0) FROM media m\(whereSQL) \(orderSQL)",
                                       arguments: StatementArguments(args))
        var out: [Float] = []
        if let hint = try? Int.fetchOne(db, sql: "SELECT COUNT(*) FROM media m\(whereSQL)", arguments: StatementArguments(args)) {
            out.reserveCapacity(hint)
        }
        while let row = try rows.next() { out.append(Float(row[0] as Double)) }
        return out
    }

    static func count(_ db: Database, filter: MediaGridFilter) throws -> Int {
        let (clauses, args) = whereComponents(for: filter)
        let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM media m" + whereSQL,
                                arguments: StatementArguments(args)) ?? 0
    }

    static func yearOffsets(_ db: Database, filter: MediaGridFilter, sort: MediaGridSort) throws -> [YearOffset] {
        var (clauses, args) = whereComponents(for: filter)
        clauses.append("m.captured_local IS NOT NULL")
        clauses.append("length(m.captured_local) >= 4")
        let whereSQL = " WHERE " + clauses.joined(separator: " AND ")
        let dir = sort == .newestFirst ? "DESC" : "ASC"
        let sql = """
            SELECT CAST(substr(m.captured_local, 1, 4) AS INTEGER) AS yr, COUNT(*) AS cnt
            FROM media m
            \(whereSQL)
            GROUP BY yr
            HAVING yr > 0
            ORDER BY yr \(dir)
            """
        let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
        var offsets: [YearOffset] = []
        offsets.reserveCapacity(rows.count)
        var runningIndex = 0
        for row in rows {
            let year: Int = row["yr"]
            let count: Int = row["cnt"]
            guard count > 0 else { continue }
            offsets.append(YearOffset(year: year, firstIndex: runningIndex, count: count))
            runningIndex += count
        }
        return offsets
    }

    /// Computes both total matching count and per-year offsets in a single grouped SQL scan.
    static func gridMetadata(_ db: Database, filter: MediaGridFilter, sort: MediaGridSort) throws -> (totalCount: Int, yearOffsets: [YearOffset]) {
        let (clauses, args) = whereComponents(for: filter)
        let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let dir = sort == .newestFirst ? "DESC" : "ASC"
        let sql = """
            SELECT CASE WHEN m.captured_local IS NOT NULL AND length(m.captured_local) >= 4
                        THEN CAST(substr(m.captured_local, 1, 4) AS INTEGER)
                        ELSE 0 END AS yr,
                   COUNT(*) AS cnt
            FROM media m
            \(whereSQL)
            GROUP BY yr
            ORDER BY yr \(dir)
            """
        let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
        var total = 0
        var offsets: [YearOffset] = []
        offsets.reserveCapacity(rows.count)
        var runningIndex = 0
        for row in rows {
            let year: Int = row["yr"]
            let count: Int = row["cnt"]
            guard count > 0 else { continue }
            total += count
            if year > 0 {
                offsets.append(YearOffset(year: year, firstIndex: runningIndex, count: count))
                runningIndex += count
            }
        }
        return (totalCount: total, yearOffsets: offsets)
    }

    static func filteredMediaIDs(_ db: Database, filter: MediaGridFilter) throws -> Set<Int64>? {
        let hasSQLFilter = !filter.includeHidden
            || filter.kind != .all
            || filter.gpsFilter != .all
            || filter.placeID != nil
            || !filter.subjectIDs.isEmpty
            || !filter.years.isEmpty
            || !filter.months.isEmpty
        guard hasSQLFilter else { return nil }
        let (clauses, args) = whereComponents(for: filter, includeQuery: false)
        let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let ids = try Int64.fetchAll(db, sql: "SELECT m.id FROM media m" + whereSQL,
                                     arguments: StatementArguments(args))
        return Set(ids)
    }

    static func searchFTS(
        _ db: Database,
        query: String,
        filter: MediaGridFilter,
        limit: Int
    ) throws -> [(mediaID: Int64, score: Double)] {
        let safeLimit = max(0, limit)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard safeLimit > 0, !trimmed.isEmpty,
              let matchExpr = ftsMatchExpression(for: trimmed) else {
            return []
        }
        var (clauses, args) = whereComponents(for: filter, includeQuery: false)
        clauses.append("media_fts MATCH ?")
        args.append(matchExpr)
        args.append(safeLimit)
        let whereSQL = " WHERE " + clauses.joined(separator: " AND ")
        let sql = """
            SELECT m.id, -bm25(media_fts) AS rank_score
            FROM media_fts
            JOIN media m ON m.id = media_fts.rowid
            \(whereSQL)
            ORDER BY rank_score DESC, m.captured_local IS NULL ASC, m.captured_local DESC, m.id DESC
            LIMIT ?
            """
        return try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args)).map { row in
            let rawScore: Double = row["rank_score"] ?? 0
            return (mediaID: row["id"], score: max(1e-6, rawScore))
        }
    }

    static let gridColumns = """
        m.id, m.path, m.kind, m.size, m.mtime, m.captured_local, m.duration_sec,
        m.gps_source, m.location_overridden, m.is_favorite, m.is_hidden,
        m.place_id, p.name AS place_name, m.aspect
        """

    static func gridRow(from row: Row) -> MediaGridRow {
        let kindRaw: String = row["kind"]
        let gpsRaw: String? = row["gps_source"]
        return MediaGridRow(
            id: row["id"],
            path: row["path"],
            kind: MediaKind(rawValue: kindRaw) ?? .photo,
            size: row["size"],
            mtime: row["mtime"],
            capturedLocal: row["captured_local"],
            durationSec: row["duration_sec"],
            gpsSource: gpsRaw.flatMap(GPSSource.init(rawValue:)),
            locationOverridden: (row["location_overridden"] as Int64? ?? 0) != 0,
            isFavorite: (row["is_favorite"] as Int64? ?? 0) != 0,
            isHidden: (row["is_hidden"] as Int64? ?? 0) != 0,
            placeID: row["place_id"],
            placeName: row["place_name"],
            aspect: row["aspect"]
        )
    }
}

extension LibraryQueries {
    public func fetchMediaPage(
        filter: MediaGridFilter = MediaGridFilter(),
        sort: MediaGridSort = .newestFirst,
        limit: Int = 200,
        offset: Int = 0
    ) throws -> [MediaGridRow] {
        try readPool.read { db in
            try MediaGridQuery.fetchPage(db, filter: filter, sort: sort, limit: limit, offset: offset)
        }
    }

    public func mediaAspects(
        filter: MediaGridFilter = MediaGridFilter(),
        sort: MediaGridSort = .newestFirst
    ) throws -> [Float] {
        try readPool.read { db in
            try MediaGridQuery.aspects(db, filter: filter, sort: sort)
        }
    }

    public func countMedia(filter: MediaGridFilter = MediaGridFilter()) throws -> Int {
        try readPool.read { db in
            try MediaGridQuery.count(db, filter: filter)
        }
    }

    public func yearOffsets(
        filter: MediaGridFilter = MediaGridFilter(),
        sort: MediaGridSort = .newestFirst
    ) throws -> [YearOffset] {
        try readPool.read { db in
            try MediaGridQuery.yearOffsets(db, filter: filter, sort: sort)
        }
    }

    public func gridMetadata(
        filter: MediaGridFilter = MediaGridFilter(),
        sort: MediaGridSort = .newestFirst
    ) throws -> (totalCount: Int, yearOffsets: [YearOffset]) {
        try readPool.read { db in
            try MediaGridQuery.gridMetadata(db, filter: filter, sort: sort)
        }
    }

    public func searchMediaFTS(
        query: String,
        filter: MediaGridFilter = MediaGridFilter(),
        limit: Int = 200
    ) throws -> [(mediaID: Int64, score: Double)] {
        try readPool.read { db in
            try MediaGridQuery.searchFTS(db, query: query, filter: filter, limit: limit)
        }
    }

    public func filteredMediaIDs(filter: MediaGridFilter = MediaGridFilter()) throws -> Set<Int64>? {
        try readPool.read { db in
            try MediaGridQuery.filteredMediaIDs(db, filter: filter)
        }
    }
}

extension LibraryStore {
    public func fetchMediaPage(
        filter: MediaGridFilter = MediaGridFilter(),
        sort: MediaGridSort = .newestFirst,
        limit: Int = 200,
        offset: Int = 0
    ) throws -> [MediaGridRow] {
        try pool.read { db in
            try MediaGridQuery.fetchPage(db, filter: filter, sort: sort, limit: limit, offset: offset)
        }
    }

    public func mediaAspects(
        filter: MediaGridFilter = MediaGridFilter(),
        sort: MediaGridSort = .newestFirst
    ) throws -> [Float] {
        try pool.read { db in
            try MediaGridQuery.aspects(db, filter: filter, sort: sort)
        }
    }

    public func countMedia(filter: MediaGridFilter = MediaGridFilter()) throws -> Int {
        try pool.read { db in
            try MediaGridQuery.count(db, filter: filter)
        }
    }

    public func yearOffsets(
        filter: MediaGridFilter = MediaGridFilter(),
        sort: MediaGridSort = .newestFirst
    ) throws -> [YearOffset] {
        try pool.read { db in
            try MediaGridQuery.yearOffsets(db, filter: filter, sort: sort)
        }
    }

    public func gridMetadata(
        filter: MediaGridFilter = MediaGridFilter(),
        sort: MediaGridSort = .newestFirst
    ) throws -> (totalCount: Int, yearOffsets: [YearOffset]) {
        try pool.read { db in
            try MediaGridQuery.gridMetadata(db, filter: filter, sort: sort)
        }
    }

    public func searchMediaFTS(
        query: String,
        filter: MediaGridFilter = MediaGridFilter(),
        limit: Int = 200
    ) throws -> [(mediaID: Int64, score: Double)] {
        try pool.read { db in
            try MediaGridQuery.searchFTS(db, query: query, filter: filter, limit: limit)
        }
    }

    public func filteredMediaIDs(filter: MediaGridFilter = MediaGridFilter()) throws -> Set<Int64>? {
        try pool.read { db in
            try MediaGridQuery.filteredMediaIDs(db, filter: filter)
        }
    }

    /// Rebuilds the `media_fts` full-text row for `mediaID` from `media`, `places`,
    /// `media_tags` (excluding hidden tags), and `frame_tags`.
    public func rebuildMediaFTS(mediaID: Int64) throws {
        try pool.write { db in
            try Self.rebuildMediaFTS(db, mediaID: mediaID)
        }
    }

    static func rebuildMediaFTS(_ db: Database, mediaID: Int64) throws {
        try db.execute(sql: "DELETE FROM media_fts WHERE rowid = ?", arguments: [mediaID])
        // rows are always inserted with rowid = media id; a media_id scan here made the v4 migration O(n²)

        guard let row = try Row.fetchOne(db, sql: """
            SELECT m.id, m.path, m.story_text, m.transcript_text, m.ocr_text, p.name AS place_name
            FROM media m
            LEFT JOIN places p ON p.id = m.place_id
            WHERE m.id = ?
            """, arguments: [mediaID]) else {
            return
        }

        let mediaTags = try String.fetchAll(db, sql: """
            SELECT label FROM media_tags WHERE media_id = ? AND is_hidden = 0
            """, arguments: [mediaID])
        let frameTags = try String.fetchAll(db, sql: """
            SELECT DISTINCT ft.label
            FROM frame_tags ft
            JOIN media_frames mf ON mf.id = ft.frame_id
            WHERE mf.media_id = ?
              AND ft.label NOT IN (
                  SELECT label FROM media_tags WHERE media_id = ? AND group_kind = 'picture' AND is_hidden = 1
              )
            """, arguments: [mediaID, mediaID])

        var seen = Set<String>()
        var labels: [String] = []
        for label in mediaTags + frameTags where seen.insert(label).inserted {
            labels.append(label)
        }

        let path: String = row["path"]
        let folderPath = (path as NSString).deletingLastPathComponent
        let storyText: String = row["story_text"] ?? ""
        let transcriptText: String = row["transcript_text"] ?? ""
        let ocrText: String = row["ocr_text"] ?? ""
        let placeName: String = row["place_name"] ?? ""
        let tagsText = labels.joined(separator: " ")

        try db.execute(sql: """
            INSERT INTO media_fts (rowid, media_id, story_text, transcript_text, ocr_text, tags_text, place_name, folder_path)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [mediaID, mediaID, storyText, transcriptText, ocrText, tagsText, placeName, folderPath])
    }
}

/// Lightweight viewport marker row queried via GRDB's shared pool during map pan/zoom.
public struct ViewportMediaPoint: Sendable, Hashable, Identifiable {
    public var id: Int64
    public var path: String
    public var kind: MediaKind
    public var size: Int64
    public var capturedLocal: String?
    public var latitude: Double
    public var longitude: Double
    public var isInferred: Bool
    public var placeID: Int64?
    public var placeName: String?
}

extension LibraryStore {
    /// Fetches up to `limit` media markers inside the given geographic bounds using the shared GRDB pool.
    public func fetchMediaMarkersInBounds(
        minLat: Double,
        maxLat: Double,
        minLon: Double,
        maxLon: Double,
        filter: MediaGridFilter,
        limit: Int = 120
    ) throws -> [ViewportMediaPoint] {
        let clampedLimit = max(1, min(limit, 300))
        return try pool.read { db in
            var (clauses, args) = MediaGridQuery.whereComponents(for: filter, includeQuery: false)
            clauses.append("""
                ((m.location_overridden = 1 AND m.manual_lat BETWEEN ? AND ? AND m.manual_lon BETWEEN ? AND ?)
                 OR (m.location_overridden = 0 AND m.lat BETWEEN ? AND ? AND m.lon BETWEEN ? AND ?))
                """)
            args.append(contentsOf: [minLat, maxLat, minLon, maxLon, minLat, maxLat, minLon, maxLon])
            args.append(clampedLimit)

            let sql = """
                SELECT m.id, m.path, m.kind, m.size, m.captured_local,
                       CASE WHEN m.location_overridden = 1 THEN m.manual_lat ELSE m.lat END AS eff_lat,
                       CASE WHEN m.location_overridden = 1 THEN m.manual_lon ELSE m.lon END AS eff_lon,
                       m.gps_source, m.location_overridden, m.place_id, p.name AS place_name
                FROM media m
                LEFT JOIN places p ON p.id = m.place_id
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY m.is_favorite DESC, m.captured_local DESC, m.id DESC
                LIMIT ?
                """
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            return rows.compactMap { row in
                guard let lat: Double = row["eff_lat"],
                      let lon: Double = row["eff_lon"] else { return nil }
                let gpsSource: String? = row["gps_source"]
                let overridden = (row["location_overridden"] as Int64? ?? 0) != 0
                return ViewportMediaPoint(
                    id: row["id"],
                    path: row["path"] ?? "",
                    kind: MediaKind(rawValue: row["kind"] ?? "photo") ?? .photo,
                    size: row["size"] ?? 0,
                    capturedLocal: row["captured_local"],
                    latitude: lat,
                    longitude: lon,
                    isInferred: !overridden && gpsSource == GPSSource.inferred.rawValue,
                    placeID: row["place_id"],
                    placeName: row["place_name"]
                )
            }
        }
    }
}
