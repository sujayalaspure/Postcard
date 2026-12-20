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

public struct AudioAnalysisWrite: Sendable {
    public var mediaID: Int64
    public var soundTags: [String]
    public var transcript: String?

    public init(mediaID: Int64, soundTags: [String], transcript: String?) {
        self.mediaID = mediaID
        self.soundTags = soundTags
        self.transcript = transcript
    }
}

public struct VLMStoryWrite: Sendable {
    public var mediaID: Int64
    public var vlmModel: String
    public var story: String?
    public var actions: [String]
    public var objects: [String]

    public init(mediaID: Int64, vlmModel: String, story: String?, actions: [String], objects: [String]) {
        self.mediaID = mediaID
        self.vlmModel = vlmModel
        self.story = story
        self.actions = actions
        self.objects = objects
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
        try saveAudioAnalysisBatch([AudioAnalysisWrite(mediaID: mediaID, soundTags: soundTags, transcript: transcript)])
    }

    /// Persists a batch of audio/speech analysis results in a single write transaction.
    public func saveAudioAnalysisBatch(_ items: [AudioAnalysisWrite]) throws {
        guard !items.isEmpty else { return }
        let nowISO = Timestamps.iso(Date())
        try pool.write { db in
            for item in items {
                guard try Bool.fetchOne(db, sql: "SELECT 1 FROM media WHERE id = ?", arguments: [item.mediaID]) == true else {
                    continue
                }
                let trimmedTranscript = item.transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
                let storedTranscript = (trimmedTranscript?.isEmpty == false) ? trimmedTranscript : nil
                try db.execute(sql: """
                    UPDATE media
                    SET transcript_text = ?, audio_indexed_at = ?
                    WHERE id = ?
                    """, arguments: [storedTranscript, nowISO, item.mediaID])
                try Self.replaceAutoTags(db, mediaID: item.mediaID, groupKind: .sound, labels: item.soundTags)
                try Self.rebuildMediaFTS(db, mediaID: item.mediaID)
            }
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
        try saveVLMStoryBatch([
            VLMStoryWrite(
                mediaID: mediaID,
                vlmModel: vlmModel,
                story: story,
                actions: actions,
                objects: objects
            )
        ])
    }

    /// Saves a batch of VLM story results in a single write transaction.
    public func saveVLMStoryBatch(_ items: [VLMStoryWrite]) throws {
        guard !items.isEmpty else { return }
        try pool.write { db in
            for item in items {
                guard try Bool.fetchOne(db, sql: "SELECT 1 FROM media WHERE id = ?", arguments: [item.mediaID]) == true else {
                    continue
                }
                let trimmedStory = item.story?.trimmingCharacters(in: .whitespacesAndNewlines)
                let storedStory = (trimmedStory?.isEmpty == false) ? trimmedStory : nil
                try db.execute(sql: """
                    UPDATE media
                    SET story_text = CASE WHEN story_edited = 0 THEN ? ELSE story_text END,
                        vlm_model = ?
                    WHERE id = ?
                    """, arguments: [storedStory, item.vlmModel, item.mediaID])
                try Self.replaceAutoTags(db, mediaID: item.mediaID, groupKind: .action, labels: item.actions)
                try Self.replaceAutoTags(db, mediaID: item.mediaID, groupKind: .picture, labels: item.objects)
                try Self.rebuildMediaFTS(db, mediaID: item.mediaID)
            }
        }
    }
}
