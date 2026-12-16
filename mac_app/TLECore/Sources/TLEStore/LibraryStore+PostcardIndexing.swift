// Candidate queries and persistence helpers for Postcard V2 audio and VLM indexing stages.

import Foundation
import GRDB
import TLEModels

public struct AudioIndexCandidate: Sendable, Hashable {
    public var mediaID: Int64
    public var file: MediaFile

    public init(mediaID: Int64, file: MediaFile) {
        self.mediaID = mediaID
        self.file = file
    }
}

public struct VLMStoryCandidate: Sendable, Hashable {
    public var mediaID: Int64
    public var file: MediaFile
    public var frameTimestamps: [Double]

    public init(mediaID: Int64, file: MediaFile, frameTimestamps: [Double] = []) {
        self.mediaID = mediaID
        self.file = file
        self.frameTimestamps = frameTimestamps
    }
}

extension LibraryStore {
    /// Video items whose audio/speech pass has not run yet.
    public func fetchAudioIndexCandidates(underFolders folders: [String]? = nil) throws -> [AudioIndexCandidate] {
        var sql = """
            SELECT id, path, kind, size, mtime
            FROM media
            WHERE kind = 'video' AND audio_indexed_at IS NULL
            """
        var args: [any DatabaseValueConvertible] = []
        if let folders, !folders.isEmpty {
            let ranges = folders.map(pathRange(under:))
            sql += " AND (" + ranges.map { _ in "(path >= ? AND path < ?)" }.joined(separator: " OR ") + ")"
            for r in ranges { args += [r.lower, r.upper] }
        }
        sql += " ORDER BY path"
        return try pool.read { db in
            try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args)).map { row in
                AudioIndexCandidate(
                    mediaID: row["id"],
                    file: MediaFile(
                        path: row["path"],
                        size: row["size"],
                        mtime: row["mtime"],
                        kind: MediaKind(rawValue: row["kind"]) ?? .video
                    )
                )
            }
        }
    }

    /// Persists sound tags, speech transcript, and `audio_indexed_at`, then syncs `media_fts`.
    public func saveAudioAnalysis(mediaID: Int64, soundTags: [String], transcript: String?) throws {
        let trimmedTranscript = transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
        let storedTranscript = (trimmedTranscript?.isEmpty == false) ? trimmedTranscript : nil
        try pool.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM media WHERE id = ?", arguments: [mediaID]) == true else {
                return
            }
            try db.execute(sql: """
                UPDATE media
                SET transcript_text = ?, audio_indexed_at = ?
                WHERE id = ?
                """, arguments: [storedTranscript, Timestamps.iso(Date()), mediaID])
            try Self.replaceAutoTags(db, mediaID: mediaID, groupKind: .sound, labels: soundTags)
            try Self.rebuildMediaFTS(db, mediaID: mediaID)
        }
    }

    /// Media items needing VLM story generation (skips `story_edited = 1` and already-indexed `vlmModel`).
    public func fetchVLMStoryCandidates(
        vlmModel: String,
        underFolders folders: [String]? = nil
    ) throws -> [VLMStoryCandidate] {
        var sql = """
            SELECT id, path, kind, size, mtime
            FROM media
            WHERE story_edited = 0 AND (vlm_model IS NULL OR vlm_model != ?)
            """
        var args: [any DatabaseValueConvertible] = [vlmModel]
        if let folders, !folders.isEmpty {
            let ranges = folders.map(pathRange(under:))
            sql += " AND (" + ranges.map { _ in "(path >= ? AND path < ?)" }.joined(separator: " OR ") + ")"
            for r in ranges { args += [r.lower, r.upper] }
        }
        sql += " ORDER BY path"

        return try pool.read { db in
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            let mediaIDs: [Int64] = rows.map { $0["id"] }
            var timestampsByID: [Int64: [Double]] = [:]

            for start in stride(from: 0, to: mediaIDs.count, by: 500) {
                let slice = Array(mediaIDs[start..<min(start + 500, mediaIDs.count)])
                let marks = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let frameRows = try Row.fetchAll(db, sql: """
                    SELECT media_id, time_sec
                    FROM media_frames
                    WHERE media_id IN (\(marks)) AND time_sec IS NOT NULL
                    ORDER BY media_id ASC, time_sec ASC
                    """, arguments: StatementArguments(slice))
                for fr in frameRows {
                    let mid: Int64 = fr["media_id"]
                    if let t: Double = fr["time_sec"] {
                        timestampsByID[mid, default: []].append(t)
                    }
                }
            }

            return rows.map { row in
                let mid: Int64 = row["id"]
                return VLMStoryCandidate(
                    mediaID: mid,
                    file: MediaFile(
                        path: row["path"],
                        size: row["size"],
                        mtime: row["mtime"],
                        kind: MediaKind(rawValue: row["kind"]) ?? .photo
                    ),
                    frameTimestamps: timestampsByID[mid] ?? []
                )
            }
        }
    }

    /// Saves VLM story and action/picture auto-tags while never overwriting user-edited stories
    /// (`story_edited = 1`) or manual/hidden tags, then syncs `media_fts`.
    public func saveVLMStory(
        mediaID: Int64,
        vlmModel: String,
        story: String?,
        actions: [String],
        objects: [String]
    ) throws {
        let trimmedStory = story?.trimmingCharacters(in: .whitespacesAndNewlines)
        let storedStory = (trimmedStory?.isEmpty == false) ? trimmedStory : nil
        try pool.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM media WHERE id = ?", arguments: [mediaID]) == true else {
                return
            }
            try db.execute(sql: """
                UPDATE media
                SET story_text = CASE WHEN story_edited = 0 THEN ? ELSE story_text END,
                    vlm_model = ?
                WHERE id = ?
                """, arguments: [storedStory, vlmModel, mediaID])
            try Self.replaceAutoTags(db, mediaID: mediaID, groupKind: .action, labels: actions)
            try Self.replaceAutoTags(db, mediaID: mediaID, groupKind: .picture, labels: objects)
            try Self.rebuildMediaFTS(db, mediaID: mediaID)
        }
    }
}
