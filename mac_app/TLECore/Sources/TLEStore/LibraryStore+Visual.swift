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
        try saveVisualIndexBatch([(candidate, frames, error)], model: model, indexerVersion: indexerVersion)
    }

    /// Saves a batch of indexed media items in a single SQLite write transaction.
    public func saveVisualIndexBatch(
        _ items: [(candidate: VisualIndexCandidate, frames: [IndexedFrame], error: String?)],
        model: String,
        indexerVersion: Int = currentVisualIndexerVersion
    ) throws {
        guard !items.isEmpty else { return }
        let now = Timestamps.iso(Date())
        try pool.write { db in
            let checkMedia = try db.cachedStatement(sql: "SELECT 1 FROM media WHERE id = ?")
            let deleteFrames = try db.cachedStatement(sql: "DELETE FROM media_frames WHERE media_id = ?")
            let frameSt = try db.cachedStatement(sql: """
                INSERT INTO media_frames (media_id, time_sec, people, embedding) VALUES (?, ?, ?, ?)
                """)
            let tagSt = try db.cachedStatement(sql: "INSERT OR REPLACE INTO frame_tags (frame_id, label, confidence) VALUES (?, ?, ?)")
            let indexSt = try db.cachedStatement(sql: """
                INSERT INTO visual_index (media_id, size, mtime, model, indexer_version, frame_count, error, indexed_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(media_id) DO UPDATE SET
                  size = excluded.size, mtime = excluded.mtime, model = excluded.model,
                  indexer_version = excluded.indexer_version, frame_count = excluded.frame_count,
                  error = excluded.error, indexed_at = excluded.indexed_at
                """)
            for item in items {
                let c = item.candidate
                guard try Bool.fetchOne(checkMedia, arguments: [c.mediaID]) == true else { continue }
                try deleteFrames.execute(arguments: [c.mediaID])
                for f in item.frames {
                    try frameSt.execute(arguments: [c.mediaID, f.timeSec, f.people, f.embedding])
                    let frameID = db.lastInsertedRowID
                    for t in f.tags { try tagSt.execute(arguments: [frameID, t.label, Double(t.confidence)]) }
                }
                try indexSt.execute(arguments: [c.mediaID, c.file.size, c.file.mtime, model, indexerVersion,
                                                item.frames.count, item.error, now])
            }
        }
    }

    /// Every frame embedding produced by `model`, in one packed buffer for `FrameSearch`.
    public func frameEmbeddings(model: String, dimension: Int = 512) throws -> FrameEmbeddings {
        try pool.read { db in
            let rowBytes = dimension * 2
            let expectedCount = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM media_frames f
                JOIN visual_index v ON v.media_id = f.media_id
                WHERE v.model = ?
                """, arguments: [model]) ?? 0
            var ids: [Int64] = [], media: [Int64] = [], times: [Double?] = [], people: [Int] = []
            ids.reserveCapacity(expectedCount)
            media.reserveCapacity(expectedCount)
            times.reserveCapacity(expectedCount)
            people.reserveCapacity(expectedCount)
            var packed = Data()
            packed.reserveCapacity(expectedCount * rowBytes)

            let cursor = try Row.fetchCursor(db, sql: """
                SELECT f.id, f.media_id, f.time_sec, f.people, f.embedding FROM media_frames f
                JOIN visual_index v ON v.media_id = f.media_id
                WHERE v.model = ? ORDER BY f.media_id, f.id
                """, arguments: [model])
            while let row = try cursor.next() {
                let blob: Data = row[4]
                guard blob.count == rowBytes else { continue }    // different dimension: skip
                ids.append(row[0]); media.append(row[1]); times.append(row[2])
                people.append(row[3]); packed.append(blob)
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
                             arguments: [frameID]).map { SceneTag(label: $0[0], confidence: Float($0[1] as Double)) }
        }
    }

    /// Scene tags for multiple frames in one query (strongest first per frame).
    public func frameTags(frameIDs: [Int64]) throws -> [Int64: [SceneTag]] {
        guard !frameIDs.isEmpty else { return [:] }
        return try pool.read { db in
            var result: [Int64: [SceneTag]] = [:]
            result.reserveCapacity(frameIDs.count)
            for start in stride(from: 0, to: frameIDs.count, by: 500) {
                let slice = frameIDs[start..<min(start + 500, frameIDs.count)]
                let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let rows = try Row.fetchAll(db, sql: """
                    SELECT frame_id, label, confidence FROM frame_tags
                    WHERE frame_id IN (\(marks))
                    ORDER BY frame_id, confidence DESC
                    """, arguments: StatementArguments(slice))
                for row in rows {
                    let fid: Int64 = row[0]
                    result[fid, default: []].append(SceneTag(label: row[1], confidence: Float(row[2] as Double)))
                }
            }
            return result
        }
    }

    /// Lightweight change token for `VisualSearchLoader` to avoid reloading all embeddings when unchanged.
    public func visualIndexFingerprint(model: String) throws -> (count: Int, maxIndexedAt: String?) {
        try pool.read { db in
            let row = try Row.fetchOne(db, sql: """
                SELECT COUNT(*), MAX(indexed_at) FROM visual_index WHERE model = ?
                """, arguments: [model])
            return (row?[0] ?? 0, row?[1])
        }
    }

    public func visualIndexStatus(model: String, indexerVersion: Int = currentVisualIndexerVersion) throws -> VisualIndexStatus {
        try pool.read { db in
            let pending = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM media m
                LEFT JOIN visual_index v ON v.media_id = m.id
                WHERE v.media_id IS NULL OR v.size != m.size OR v.mtime != m.mtime
                   OR v.model != ? OR v.indexer_version < ?
                """, arguments: [model, indexerVersion]) ?? 0
            let counts = try Row.fetchOne(db, sql: """
                SELECT COALESCE(SUM(error IS NULL), 0) AS indexed,
                       COALESCE(SUM(error IS NOT NULL), 0) AS failed,
                       COALESCE(SUM(frame_count), 0) AS frames
                FROM visual_index WHERE model = ?
                """, arguments: [model])
            let indexed: Int = counts?["indexed"] ?? 0
            let failed: Int = counts?["failed"] ?? 0
            let frames: Int = counts?["frames"] ?? 0
            return VisualIndexStatus(indexedMedia: indexed, failedMedia: failed, frames: frames, pendingMedia: pending)
        }
    }
}

/// Candidate media item for automatic place-cover selection, optionally enriched with visual index data.
public struct CoverCandidate: Sendable, Hashable {
    public var mediaID: Int64
    public var placeID: Int64
    public var path: String
    public var kind: MediaKind
    public var gpsSource: GPSSource?
    public var frameID: Int64?
    public var people: Int
    public var embeddingData: Data?
    public var tags: [SceneTag]

    public init(mediaID: Int64, placeID: Int64, path: String, kind: MediaKind, gpsSource: GPSSource? = nil,
                frameID: Int64? = nil, people: Int = 0, embeddingData: Data? = nil, tags: [SceneTag] = []) {
        self.mediaID = mediaID
        self.placeID = placeID
        self.path = path
        self.kind = kind
        self.gpsSource = gpsSource
        self.frameID = frameID
        self.people = people
        self.embeddingData = embeddingData
        self.tags = tags
    }
}

extension LibraryStore {
    /// Returns candidates for each requested `placeID` in capture order, enriched with the first
    /// indexed frame (and its scene tags) when `model` is provided and indexed.
    public func coverCandidates(forPlaceIDs placeIDs: [Int64], model: String?) throws -> [Int64: [CoverCandidate]] {
        guard !placeIDs.isEmpty else { return [:] }
        return try pool.read { db in
            var grouped: [Int64: [CoverCandidate]] = [:]
            var mediaIndexByID: [Int64: (placeID: Int64, index: Int)] = [:]
            var mediaIDs: [Int64] = []

            for start in stride(from: 0, to: placeIDs.count, by: 500) {
                let slice = Array(placeIDs[start..<min(start + 500, placeIDs.count)])
                let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let rows = try Row.fetchAll(db, sql: """
                    SELECT id, place_id, path, kind, gps_source
                    FROM media
                    WHERE place_id IN (\(marks))
                    ORDER BY place_id, captured_local IS NULL, captured_local, path
                    """, arguments: StatementArguments(slice))
                for row in rows {
                    let mid: Int64 = row["id"]
                    let pid: Int64 = row["place_id"]
                    let cand = CoverCandidate(
                        mediaID: mid,
                        placeID: pid,
                        path: row["path"],
                        kind: MediaKind(rawValue: row["kind"]) ?? .photo,
                        gpsSource: (row["gps_source"] as String?).flatMap(GPSSource.init(rawValue:))
                    )
                    let idx = grouped[pid, default: []].count
                    grouped[pid, default: []].append(cand)
                    mediaIndexByID[mid] = (pid, idx)
                    mediaIDs.append(mid)
                }
            }

            guard let model, !mediaIDs.isEmpty else { return grouped }

            var frameIDs: [Int64] = []
            var mediaByFrame: [Int64: Int64] = [:]
            for start in stride(from: 0, to: mediaIDs.count, by: 500) {
                let slice = Array(mediaIDs[start..<min(start + 500, mediaIDs.count)])
                let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
                var args: [any DatabaseValueConvertible] = [model]
                args.append(contentsOf: slice)
                let rows = try Row.fetchAll(db, sql: """
                    SELECT f.id, f.media_id, f.people, f.embedding
                    FROM media_frames f
                    JOIN visual_index v ON v.media_id = f.media_id
                    WHERE v.model = ? AND f.media_id IN (\(marks))
                    ORDER BY f.media_id, f.time_sec IS NOT NULL, f.id
                    """, arguments: StatementArguments(args))
                for row in rows {
                    let mid: Int64 = row["media_id"]
                    guard let pos = mediaIndexByID[mid],
                          grouped[pos.placeID]?[pos.index].frameID == nil else { continue }
                    let fid: Int64 = row["id"]
                    grouped[pos.placeID]?[pos.index].frameID = fid
                    grouped[pos.placeID]?[pos.index].people = row["people"]
                    grouped[pos.placeID]?[pos.index].embeddingData = row["embedding"]
                    frameIDs.append(fid)
                    mediaByFrame[fid] = mid
                }
            }

            for start in stride(from: 0, to: frameIDs.count, by: 500) {
                let slice = Array(frameIDs[start..<min(start + 500, frameIDs.count)])
                let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let rows = try Row.fetchAll(db, sql: """
                    SELECT frame_id, label, confidence
                    FROM frame_tags
                    WHERE frame_id IN (\(marks))
                    ORDER BY frame_id, confidence DESC
                    """, arguments: StatementArguments(slice))
                for row in rows {
                    let fid: Int64 = row["frame_id"]
                    guard let mid = mediaByFrame[fid], let pos = mediaIndexByID[mid] else { continue }
                    grouped[pos.placeID]?[pos.index].tags.append(
                        SceneTag(label: row["label"], confidence: Float(row["confidence"] as Double))
                    )
                }
            }
            return grouped
        }
    }
}
