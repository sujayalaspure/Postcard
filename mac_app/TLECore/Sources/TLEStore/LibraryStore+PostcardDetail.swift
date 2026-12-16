// Postcard V2 detail queries, folder-neighbor lookups, and non-destructive SQLite mutations.

import Foundation
import GRDB
import TLEModels

enum PostcardDetailQuery {
    static func fetchMediaDetail(_ db: Database, mediaID: Int64) throws -> PostcardMediaDetail? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT m.id, m.folder_id, m.path, m.kind, m.size, m.mtime,
                   m.camera_model, m.duration_sec, m.captured_at, m.captured_local,
                   m.lat, m.lon, m.manual_lat, m.manual_lon, m.location_overridden, m.gps_source,
                   m.inferred_anchor_id,
                   anchor.path AS inferred_anchor_path,
                   anchor.captured_local AS inferred_anchor_captured_local,
                   m.inferred_delta_sec,
                   m.place_id, p.name AS place_name,
                   m.is_favorite, m.is_hidden,
                   m.story_text, m.story_edited, m.transcript_text, m.ocr_text
            FROM media m
            LEFT JOIN places p ON p.id = m.place_id
            LEFT JOIN media anchor ON anchor.id = m.inferred_anchor_id
            WHERE m.id = ?
            """, arguments: [mediaID]) else {
            return nil
        }

        let tagRows = try Row.fetchAll(db, sql: """
            SELECT media_id, group_kind, label, is_manual, is_hidden
            FROM media_tags
            WHERE media_id = ? AND is_hidden = 0
            ORDER BY group_kind ASC, is_manual DESC, label COLLATE NOCASE ASC
            """, arguments: [mediaID])

        var tags: [MediaTag] = []
        tags.reserveCapacity(tagRows.count)
        var visiblePictureLabels = Set<String>()
        for tagRow in tagRows {
            guard let group = MediaTagGroup(rawValue: tagRow["group_kind"]) else { continue }
            let label: String = tagRow["label"]
            if group == .picture {
                visiblePictureLabels.insert(label)
            }
            tags.append(MediaTag(
                mediaID: tagRow["media_id"],
                groupKind: group,
                label: label,
                isManual: (tagRow["is_manual"] as Int64? ?? 0) != 0,
                isHidden: (tagRow["is_hidden"] as Int64? ?? 0) != 0
            ))
        }

        let frameTagLabels = try String.fetchAll(db, sql: """
            SELECT ft.label
            FROM frame_tags ft
            JOIN media_frames mf ON mf.id = ft.frame_id
            WHERE mf.media_id = ?
              AND ft.label NOT IN (
                  SELECT label FROM media_tags WHERE media_id = ? AND group_kind = 'picture' AND is_hidden = 1
              )
            GROUP BY ft.label
            ORDER BY MAX(ft.confidence) DESC, ft.label COLLATE NOCASE ASC
            """, arguments: [mediaID, mediaID])

        for label in frameTagLabels where visiblePictureLabels.insert(label).inserted {
            tags.append(MediaTag(
                mediaID: mediaID,
                groupKind: .picture,
                label: label,
                isManual: false,
                isHidden: false
            ))
        }

        let kindRaw: String = row["kind"]
        let gpsRaw: String? = row["gps_source"]
        let deltaInt64: Int64? = row["inferred_delta_sec"]

        return PostcardMediaDetail(
            id: row["id"],
            folderID: row["folder_id"],
            path: row["path"],
            kind: MediaKind(rawValue: kindRaw) ?? .photo,
            size: row["size"],
            mtime: row["mtime"],
            cameraModel: row["camera_model"],
            durationSec: row["duration_sec"],
            capturedAt: row["captured_at"],
            capturedLocal: row["captured_local"],
            lat: row["lat"],
            lon: row["lon"],
            manualLat: row["manual_lat"],
            manualLon: row["manual_lon"],
            locationOverridden: (row["location_overridden"] as Int64? ?? 0) != 0,
            gpsSource: gpsRaw.flatMap(GPSSource.init(rawValue:)),
            inferredAnchorID: row["inferred_anchor_id"],
            inferredAnchorPath: row["inferred_anchor_path"],
            inferredAnchorCapturedLocal: row["inferred_anchor_captured_local"],
            inferredDeltaSec: deltaInt64.map(Int.init),
            placeID: row["place_id"],
            placeName: row["place_name"],
            isFavorite: (row["is_favorite"] as Int64? ?? 0) != 0,
            isHidden: (row["is_hidden"] as Int64? ?? 0) != 0,
            storyText: row["story_text"],
            storyEdited: (row["story_edited"] as Int64? ?? 0) != 0,
            transcriptText: row["transcript_text"],
            ocrText: row["ocr_text"],
            tags: tags
        )
    }

    static func fetchFolderNeighbors(_ db: Database, mediaID: Int64, limit: Int) throws -> [MediaGridRow] {
        let safeLimit = max(0, limit)
        guard safeLimit > 0 else { return [] }
        guard let targetPath = try String.fetchOne(db, sql: "SELECT path FROM media WHERE id = ?", arguments: [mediaID]) else {
            return []
        }

        let parentDir = (targetPath as NSString).deletingLastPathComponent
        let range = pathRange(under: parentDir)
        let prefix = parentDir == "/" ? "/" : parentDir + "/"

        let sql = """
            SELECT \(MediaGridQuery.gridColumns)
            FROM media m
            LEFT JOIN places p ON p.id = m.place_id
            WHERE m.id != ?
              AND m.is_hidden = 0
              AND m.path >= ? AND m.path < ?
              AND instr(substr(m.path, length(?) + 1), '/') = 0
            ORDER BY m.captured_local IS NULL ASC, m.captured_local ASC, m.path ASC
            LIMIT ?
            """
        return try Row.fetchAll(db, sql: sql, arguments: [mediaID, range.lower, range.upper, prefix, safeLimit])
            .map(MediaGridQuery.gridRow(from:))
    }
}

extension LibraryQueries {
    public func fetchMediaDetail(mediaID: Int64) throws -> PostcardMediaDetail? {
        try readPool.read { db in
            try PostcardDetailQuery.fetchMediaDetail(db, mediaID: mediaID)
        }
    }

    public func fetchFolderNeighbors(mediaID: Int64, limit: Int = 50) throws -> [MediaGridRow] {
        try readPool.read { db in
            try PostcardDetailQuery.fetchFolderNeighbors(db, mediaID: mediaID, limit: limit)
        }
    }
}

extension LibraryStore {
    public func fetchMediaDetail(mediaID: Int64) throws -> PostcardMediaDetail? {
        try pool.read { db in
            try PostcardDetailQuery.fetchMediaDetail(db, mediaID: mediaID)
        }
    }

    public func fetchFolderNeighbors(mediaID: Int64, limit: Int = 50) throws -> [MediaGridRow] {
        try pool.read { db in
            try PostcardDetailQuery.fetchFolderNeighbors(db, mediaID: mediaID, limit: limit)
        }
    }

    public func setFavorite(mediaID: Int64, isFavorite: Bool) throws {
        try pool.write { db in
            try db.execute(sql: "UPDATE media SET is_favorite = ? WHERE id = ?",
                           arguments: [isFavorite ? 1 : 0, mediaID])
        }
    }

    public func setHidden(mediaID: Int64, isHidden: Bool) throws {
        try pool.write { db in
            try db.execute(sql: "UPDATE media SET is_hidden = ? WHERE id = ?",
                           arguments: [isHidden ? 1 : 0, mediaID])
        }
    }

    public func setManualLocation(mediaID: Int64, lat: Double, lon: Double) throws {
        guard lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) else {
            throw LibraryStoreError.invalidArgument("Invalid coordinate (\(lat), \(lon))")
        }
        try pool.write { db in
            try db.execute(sql: """
                UPDATE media
                SET manual_lat = ?, manual_lon = ?, location_overridden = 1
                WHERE id = ?
                """, arguments: [lat, lon, mediaID])
        }
    }

    public func clearLocation(mediaID: Int64) throws {
        try pool.write { db in
            try db.execute(sql: """
                UPDATE media
                SET manual_lat = NULL, manual_lon = NULL, location_overridden = 1
                WHERE id = ?
                """, arguments: [mediaID])
        }
    }

    public func setStoryText(mediaID: Int64, text: String?) throws {
        let stored = (text?.isEmpty == true) ? nil : text
        try pool.write { db in
            try db.execute(sql: """
                UPDATE media
                SET story_text = ?, story_edited = 1
                WHERE id = ?
                """, arguments: [stored, mediaID])
            try Self.rebuildMediaFTS(db, mediaID: mediaID)
        }
    }

    public func addKeyword(mediaID: Int64, label: String) throws {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try pool.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM media WHERE id = ?", arguments: [mediaID]) == true else {
                return
            }
            try db.execute(sql: """
                INSERT INTO media_tags (media_id, group_kind, label, is_manual, is_hidden)
                VALUES (?, ?, ?, 1, 0)
                ON CONFLICT(media_id, group_kind, label) DO UPDATE SET
                  is_manual = 1,
                  is_hidden = 0
                """, arguments: [mediaID, MediaTagGroup.keyword.rawValue, trimmed])
            try Self.rebuildMediaFTS(db, mediaID: mediaID)
        }
    }

    public func removeOrHideTag(mediaID: Int64, groupKind: MediaTagGroup, label: String) throws {
        guard !label.isEmpty else { return }
        try pool.write { db in
            if let isManualInt = try Int64.fetchOne(db, sql: """
                SELECT is_manual FROM media_tags
                WHERE media_id = ? AND group_kind = ? AND label = ?
                """, arguments: [mediaID, groupKind.rawValue, label]) {
                if isManualInt != 0 {
                    try db.execute(sql: """
                        DELETE FROM media_tags
                        WHERE media_id = ? AND group_kind = ? AND label = ?
                        """, arguments: [mediaID, groupKind.rawValue, label])
                } else {
                    try db.execute(sql: """
                        UPDATE media_tags
                        SET is_hidden = 1
                        WHERE media_id = ? AND group_kind = ? AND label = ?
                        """, arguments: [mediaID, groupKind.rawValue, label])
                }
            } else if groupKind == .picture {
                // Auto-tags surfaced from `frame_tags` may not have a `media_tags` row yet;
                // persist a hidden row so dismissing stays effective in detail and FTS5.
                let existsInFrames = try Bool.fetchOne(db, sql: """
                    SELECT 1
                    FROM frame_tags ft
                    JOIN media_frames mf ON mf.id = ft.frame_id
                    WHERE mf.media_id = ? AND ft.label = ?
                    LIMIT 1
                    """, arguments: [mediaID, label]) ?? false
                if existsInFrames {
                    try db.execute(sql: """
                        INSERT INTO media_tags (media_id, group_kind, label, is_manual, is_hidden)
                        VALUES (?, 'picture', ?, 0, 1)
                        ON CONFLICT(media_id, group_kind, label) DO UPDATE SET is_hidden = 1
                        """, arguments: [mediaID, label])
                }
            }
            try Self.rebuildMediaFTS(db, mediaID: mediaID)
        }
    }

    public func setOCRText(mediaID: Int64, text: String?) throws {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored = (trimmed?.isEmpty == false) ? trimmed : nil
        try pool.write { db in
            try db.execute(sql: "UPDATE media SET ocr_text = ? WHERE id = ?",
                           arguments: [stored, mediaID])
            try Self.rebuildMediaFTS(db, mediaID: mediaID)
        }
    }

    /// Replaces auto-generated tags (`is_manual = 0`) in `groupKind` while preserving any
    /// manually added tags and any previously dismissed (`is_hidden = 1`) auto-tags.
    public func saveAutoTags(mediaID: Int64, groupKind: MediaTagGroup, labels: [String]) throws {
        try pool.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM media WHERE id = ?", arguments: [mediaID]) == true else {
                return
            }
            try Self.replaceAutoTags(db, mediaID: mediaID, groupKind: groupKind, labels: labels)
            if groupKind == .sound {
                try db.execute(sql: "UPDATE media SET audio_indexed_at = ? WHERE id = ?",
                               arguments: [Timestamps.iso(Date()), mediaID])
            }
            try Self.rebuildMediaFTS(db, mediaID: mediaID)
        }
    }

    static func replaceAutoTags(
        _ db: Database,
        mediaID: Int64,
        groupKind: MediaTagGroup,
        labels: [String]
    ) throws {
        try db.execute(sql: """
            DELETE FROM media_tags
            WHERE media_id = ? AND group_kind = ? AND is_manual = 0 AND is_hidden = 0
            """, arguments: [mediaID, groupKind.rawValue])

        var seen = Set<String>()
        let insertSt = try db.cachedStatement(sql: """
            INSERT INTO media_tags (media_id, group_kind, label, is_manual, is_hidden)
            VALUES (?, ?, ?, 0, 0)
            ON CONFLICT(media_id, group_kind, label) DO NOTHING
            """)
        for raw in labels {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            try insertSt.execute(arguments: [mediaID, groupKind.rawValue, clean])
        }
    }
}
