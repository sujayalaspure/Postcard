// Visual index storage: which media are indexed, their frame embeddings and scene tags.
// Tables are described in SCHEMA.md (migration v2).

import Foundation
import GRDB
import TLEModels

extension LibraryStore {
    /// Media that have no index row, changed on disk since indexing (size/mtime), were indexed with
    /// another model or an older indexer version. Ordered by path, which keeps reads on a spinning
    /// drive mostly sequential. `folders == nil` means the whole library.
    public func visualIndexCandidates(model: String, indexerVersion: Int = currentVisualIndexerVersion,
                                      underFolders folders: [String]? = nil) throws -> [VisualIndexCandidate] {
        var sql = """
            SELECT m.id, m.path, m.kind, m.size, m.mtime FROM media m
            LEFT JOIN visual_index v ON v.media_id = m.id
            WHERE (v.media_id IS NULL OR v.size != m.size OR v.mtime != m.mtime
                   OR v.model != ? OR v.indexer_version < ?)
            """
        var args: [any DatabaseValueConvertible] = [model, indexerVersion]
        if let folders, !folders.isEmpty {
            let ranges = folders.map(pathRange(under:))
            sql += " AND (" + ranges.map { _ in "(m.path >= ? AND m.path < ?)" }.joined(separator: " OR ") + ")"
            for r in ranges { args += [r.lower, r.upper] }
        }
        sql += " ORDER BY m.path"
        return try pool.read { db in
            try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args)).map { row in
                VisualIndexCandidate(mediaID: row["id"], file: MediaFile(
                    path: row["path"], size: row["size"], mtime: row["mtime"],
                    kind: MediaKind(rawValue: row["kind"]) ?? .photo))
            }
        }
    }

    /// Replaces the frames of one media file and records that it was indexed. With `error` set and
    /// no frames, the file is remembered as failed and not retried until it changes on disk or the
    /// indexer version is bumped. Silently does nothing if the media row is gone (deleted by a rescan).
    public func saveVisualIndex(_ candidate: VisualIndexCandidate, model: String,
                                indexerVersion: Int = currentVisualIndexerVersion,
                                frames: [IndexedFrame], error: String? = nil) throws {
        try pool.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM media WHERE id = ?", arguments: [candidate.mediaID]) == true else { return }
            try db.execute(sql: "DELETE FROM media_frames WHERE media_id = ?", arguments: [candidate.mediaID])
            let frameSt = try db.cachedStatement(sql: """
                INSERT INTO media_frames (media_id, time_sec, people, embedding) VALUES (?, ?, ?, ?)
                """)
            let tagSt = try db.cachedStatement(sql: "INSERT OR REPLACE INTO frame_tags (frame_id, label, confidence) VALUES (?, ?, ?)")
            for f in frames {
                try frameSt.execute(arguments: [candidate.mediaID, f.timeSec, f.people, f.embedding])
                let frameID = db.lastInsertedRowID
                for t in f.tags { try tagSt.execute(arguments: [frameID, t.label, Double(t.confidence)]) }
            }
            try db.execute(sql: """
                INSERT INTO visual_index (media_id, size, mtime, model, indexer_version, frame_count, error, indexed_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(media_id) DO UPDATE SET
                  size = excluded.size, mtime = excluded.mtime, model = excluded.model,
                  indexer_version = excluded.indexer_version, frame_count = excluded.frame_count,
                  error = excluded.error, indexed_at = excluded.indexed_at
                """, arguments: [candidate.mediaID, candidate.file.size, candidate.file.mtime, model, indexerVersion,
                                 frames.count, error, Timestamps.iso(Date())])
        }
    }

    /// Every frame embedding produced by `model`, in one packed buffer for `FrameSearch`.
    public func frameEmbeddings(model: String, dimension: Int = 512) throws -> FrameEmbeddings {
        try pool.read { db in
            var ids: [Int64] = [], media: [Int64] = [], times: [Double?] = [], people: [Int] = []
            var packed = Data()
            let rowBytes = dimension * 2
            let cursor = try Row.fetchCursor(db, sql: """
                SELECT f.id, f.media_id, f.time_sec, f.people, f.embedding FROM media_frames f
                JOIN visual_index v ON v.media_id = f.media_id
                WHERE v.model = ? ORDER BY f.id
                """, arguments: [model])
            while let row = try cursor.next() {
                let blob: Data = row["embedding"]
                guard blob.count == rowBytes else { continue }    // different dimension: skip
                ids.append(row["id"]); media.append(row["media_id"]); times.append(row["time_sec"])
                people.append(row["people"]); packed.append(blob)
            }
            return FrameEmbeddings(dimension: dimension, frameIDs: ids, mediaIDs: media, times: times,
                                   people: people, packed: packed)
        }
    }

    /// Display info for search results (missing ids are omitted).
    public func mediaInfo(ids: [Int64]) throws -> [Int64: MediaInfo] {
        try pool.read { db in
            var result: [Int64: MediaInfo] = [:]
            for start in stride(from: 0, to: ids.count, by: 500) {
                let slice = Array(ids[start..<min(start + 500, ids.count)])
                let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
                for row in try Row.fetchAll(db, sql: """
                    SELECT m.id, m.path, m.kind, m.captured_local, m.place_id, p.name AS place_name
                    FROM media m LEFT JOIN places p ON p.id = m.place_id WHERE m.id IN (\(marks))
                    """, arguments: StatementArguments(slice)) {
                    let id: Int64 = row["id"]
                    result[id] = MediaInfo(id: id, path: row["path"], kind: MediaKind(rawValue: row["kind"]) ?? .photo,
                                           captured: (row["captured_local"] as String?).flatMap(LocalDateTime.init(isoString:)),
                                           placeID: row["place_id"], placeName: row["place_name"])
                }
            }
            return result
        }
    }

    /// Media ids matching simple filters, for narrowing a visual search. Dates compare on
    /// `captured_local` (`YYYY-MM-DD` prefixes work: `to` is inclusive of that whole day).
    public func mediaIDs(kind: MediaKind? = nil, fromLocal: String? = nil, toLocal: String? = nil,
                         underFolders folders: [String]? = nil, inPlaces placeIDs: [Int64]? = nil) throws -> Set<Int64> {
        var clauses: [String] = []
        var args: [any DatabaseValueConvertible] = []
        if let placeIDs {
            guard !placeIDs.isEmpty else { return [] }
            clauses.append("place_id IN (" + placeIDs.map { _ in "?" }.joined(separator: ",") + ")")
            args += placeIDs
        }
        if let kind { clauses.append("kind = ?"); args.append(kind.rawValue) }
        if let fromLocal { clauses.append("captured_local >= ?"); args.append(fromLocal) }
        if let toLocal { clauses.append("captured_local <= ?"); args.append(toLocal + "\u{FFFF}") }
        if let folders, !folders.isEmpty {
            let ranges = folders.map(pathRange(under:))
            clauses.append("(" + ranges.map { _ in "(path >= ? AND path < ?)" }.joined(separator: " OR ") + ")")
            for r in ranges { args += [r.lower, r.upper] }
        }
        let sql = "SELECT id FROM media" + (clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND "))
        return try pool.read { Set(try Int64.fetchAll($0, sql: sql, arguments: StatementArguments(args))) }
    }

    /// Per library folder: how many media it has and how many are indexed by `model` (failed
    /// files count as indexed: there's nothing more to do for them). Keyed by folder path.
    public func visualIndexCounts(model: String, indexerVersion: Int = currentVisualIndexerVersion) throws -> [String: (total: Int, indexed: Int)] {
        try pool.read { db in
            var result: [String: (total: Int, indexed: Int)] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT f.path, COUNT(m.id) AS total,
                       SUM(v.media_id IS NOT NULL AND v.size = m.size AND v.mtime = m.mtime
                           AND v.model = ? AND v.indexer_version >= ?) AS indexed
                FROM folders f JOIN media m ON m.folder_id = f.id
                LEFT JOIN visual_index v ON v.media_id = m.id
                GROUP BY f.id
                """, arguments: [model, indexerVersion]) {
                result[row["path"]] = (row["total"], row["indexed"] ?? 0)
            }
            return result
        }
    }

    /// Scene tags of one frame (strongest first).
    public func frameTags(frameID: Int64) throws -> [SceneTag] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT label, confidence FROM frame_tags WHERE frame_id = ? ORDER BY confidence DESC",
                             arguments: [frameID]).map { SceneTag(label: $0["label"], confidence: Float($0["confidence"] as Double)) }
        }
    }

    public func visualIndexStatus(model: String, indexerVersion: Int = currentVisualIndexerVersion) throws -> VisualIndexStatus {
        let pending = try visualIndexCandidates(model: model, indexerVersion: indexerVersion).count
        return try pool.read { db in
            let indexed = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM visual_index WHERE model = ? AND error IS NULL", arguments: [model]) ?? 0
            let failed = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM visual_index WHERE model = ? AND error IS NOT NULL", arguments: [model]) ?? 0
            let frames = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM media_frames f JOIN visual_index v ON v.media_id = f.media_id WHERE v.model = ?
                """, arguments: [model]) ?? 0
            return VisualIndexStatus(indexedMedia: indexed, failedMedia: failed, frames: frames, pendingMedia: pending)
        }
    }
}
