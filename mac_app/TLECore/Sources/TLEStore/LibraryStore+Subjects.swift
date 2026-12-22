// Subjects (the user and their things), their tagged photos, and the scanned regions they are matched against.

import Foundation
import GRDB
import TLEModels

extension LibraryStore {
    /// The user first, then things in the order they were added.
    public func subjects() throws -> [Subject] {
        try pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT s.id, s.kind, s.name,
                       COALESCE(SUM(sm.state IN (\(SubjectMediaState.foundSQL))), 0) AS found,
                       COALESCE(SUM(sm.state = 'suggested'), 0) AS suggested
                FROM subjects s LEFT JOIN subject_media sm ON sm.subject_id = s.id
                GROUP BY s.id ORDER BY s.kind != 'me', s.id
                """).map { row in
                let id: Int64 = row["id"]
                return Subject(id: id, kind: SubjectKind(rawValue: row["kind"]) ?? .thing, name: row["name"],
                               examples: try Self.subjectMedia(db, subjectID: id, states: [.example]),
                               foundCount: row["found"], suggestedCount: row["suggested"])
            }
        }
    }

    public func addThing(name: String) throws {
        try pool.write { try $0.execute(sql: "INSERT INTO subjects (kind, name) VALUES ('thing', ?)", arguments: [name]) }
    }

    public func renameSubject(id: Int64, name: String) throws {
        try pool.write { try $0.execute(sql: "UPDATE subjects SET name = ? WHERE id = ?", arguments: [name, id]) }
    }

    /// Deletes a thing with its tags. The user's own row always stays.
    public func deleteThing(id: Int64) throws {
        try pool.write { try $0.execute(sql: "DELETE FROM subjects WHERE id = ? AND kind = 'thing'", arguments: [id]) }
    }

    /// Best matches first.
    public func subjectMedia(subjectID: Int64, states: [SubjectMediaState]) throws -> [SubjectMedia] {
        try pool.read { try Self.subjectMedia($0, subjectID: subjectID, states: states) }
    }

    private static func subjectMedia(_ db: Database, subjectID: Int64, states: [SubjectMediaState]) throws -> [SubjectMedia] {
        let list = states.map { "'\($0.rawValue)'" }.joined(separator: ",")
        return try Row.fetchAll(db, sql: """
            SELECT m.id, m.path, sm.state FROM subject_media sm JOIN media m ON m.id = sm.media_id
            WHERE sm.subject_id = ? AND sm.state IN (\(list)) ORDER BY sm.score DESC, m.id
            """, arguments: [subjectID]).compactMap { row in
            SubjectMediaState(rawValue: row["state"]).map { SubjectMedia(mediaID: row["id"], path: row["path"], state: $0) }
        }
    }

    /// Which subjects are in one photo, or were ruled out, by subject id.
    public func subjectStates(mediaID: Int64) throws -> [Int64: SubjectMediaState] {
        try pool.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT subject_id, state FROM subject_media WHERE media_id = ?", arguments: [mediaID])
            return Dictionary(uniqueKeysWithValues: rows.compactMap { row in
                SubjectMediaState(rawValue: row["state"]).map { (row["subject_id"], $0) }
            })
        }
    }

    /// Newest first.
    public func subjectEmbeddings(subjectID: Int64, states: [SubjectMediaState]) throws -> [Data] {
        let list = states.map { "'\($0.rawValue)'" }.joined(separator: ",")
        return try pool.read { try Data.fetchAll($0, sql: """
            SELECT embedding FROM subject_media WHERE subject_id = ? AND state IN (\(list)) ORDER BY rowid DESC
            """, arguments: [subjectID]) }
    }

    /// Tags a photo by hand; replaces whatever was recorded for it.
    public func addSubjectExample(subjectID: Int64, mediaID: Int64, embedding: Data) throws {
        try pool.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO subject_media (subject_id, media_id, state, score, embedding) VALUES (?, ?, 'example', 1, ?)
                """, arguments: [subjectID, mediaID, embedding])
        }
    }

    public func removeSubjectMedia(subjectID: Int64, mediaID: Int64) throws {
        try pool.write { db in
            try db.execute(sql: "DELETE FROM subject_media WHERE subject_id = ? AND media_id = ?", arguments: [subjectID, mediaID])
        }
    }

    public func setSubjectMediaState(subjectID: Int64, mediaIDs: Set<Int64>, state: SubjectMediaState) throws {
        try pool.write { db in
            let st = try db.cachedStatement(sql: "UPDATE subject_media SET state = ? WHERE subject_id = ? AND media_id = ?")
            for id in mediaIDs { try st.execute(arguments: [state.rawValue, subjectID, id]) }
        }
    }

    // MARK: - Scanned regions

    /// Photos not scanned for `kind` since they last changed, in path order. Faces are only looked
    /// for where the visual index saw people; `mediaIDs` narrows an object scan to likely photos.
    public func regionScanCandidates(kind: RegionKind, mediaIDs: Set<Int64>? = nil) throws -> [VisualIndexCandidate] {
        let people = kind == .face ? "AND EXISTS (SELECT 1 FROM media_frames f WHERE f.media_id = m.id AND f.people > 0)" : ""
        return try pool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT m.id, m.path, m.size, m.mtime FROM media m
                LEFT JOIN region_scans r ON r.media_id = m.id AND r.kind = ?
                WHERE m.kind = 'photo' AND (r.media_id IS NULL OR r.size != m.size OR r.mtime != m.mtime) \(people)
                ORDER BY m.path
                """, arguments: [kind.rawValue]).compactMap { row in
                let id: Int64 = row["id"]
                guard mediaIDs?.contains(id) ?? true else { return nil }
                return VisualIndexCandidate(mediaID: id, file: MediaFile(path: row["path"], size: row["size"], mtime: row["mtime"], kind: .photo))
            }
        }
    }

    /// Replaces the regions of scanned photos. Photos deleted meanwhile are skipped.
    public func saveRegions(_ items: [(candidate: VisualIndexCandidate, embeddings: [Data])], kind: RegionKind) throws {
        guard !items.isEmpty else { return }
        try pool.write { db in
            for (c, embeddings) in items {
                guard try Bool.fetchOne(db, sql: "SELECT 1 FROM media WHERE id = ?", arguments: [c.mediaID]) == true else { continue }
                try db.execute(sql: "DELETE FROM media_regions WHERE media_id = ? AND kind = ?", arguments: [c.mediaID, kind.rawValue])
                for e in embeddings {
                    try db.execute(sql: "INSERT INTO media_regions (media_id, kind, embedding) VALUES (?, ?, ?)",
                                   arguments: [c.mediaID, kind.rawValue, e])
                }
                try db.execute(sql: "INSERT OR REPLACE INTO region_scans (media_id, kind, size, mtime) VALUES (?, ?, ?, ?)",
                               arguments: [c.mediaID, kind.rawValue, c.file.size, c.file.mtime])
            }
        }
    }

    /// Recomputes the automatic results of a subject from the scanned regions. The user's own
    /// decisions (examples, confirmed, rejected) are kept.
    ///
    /// `makeScorer` gets the subject's yes and no embeddings once, and returns a function giving a
    /// region's score, or nil for no match.
    public func rematchSubject(id: Int64, makeScorer: (_ kind: RegionKind, _ yes: [Data], _ no: [Data]) -> (_ region: Data) -> Float?) throws {
        try pool.write { db in
            guard let raw = try String.fetchOne(db, sql: "SELECT kind FROM subjects WHERE id = ?", arguments: [id]),
                  let kind = SubjectKind(rawValue: raw) else { return }
            try db.execute(sql: "DELETE FROM subject_media WHERE subject_id = ? AND state IN ('match', 'suggested')", arguments: [id])
            let yes = try Data.fetchAll(db, sql: """
                SELECT embedding FROM subject_media WHERE subject_id = ? AND state IN ('example', 'confirmed')
                """, arguments: [id])
            guard !yes.isEmpty else { return }
            let no = try Data.fetchAll(db, sql: "SELECT embedding FROM subject_media WHERE subject_id = ? AND state = 'rejected'", arguments: [id])
            let score = makeScorer(kind.regionKind, yes, no)

            var best: [Int64: (score: Float, embedding: Data)] = [:]
            let rows = try Row.fetchCursor(db, sql: """
                SELECT media_id, embedding FROM media_regions WHERE kind = ?
                AND media_id NOT IN (SELECT media_id FROM subject_media WHERE subject_id = ?)
                """, arguments: [kind.regionKind.rawValue, id])
            while let row = try rows.next() {
                let mediaID: Int64 = row[0], embedding: Data = row[1]
                guard let s = score(embedding), s > best[mediaID]?.score ?? -1 else { continue }
                best[mediaID] = (s, embedding)
            }
            let state: SubjectMediaState = kind == .me ? .match : .suggested
            for (mediaID, hit) in best {
                try db.execute(sql: "INSERT INTO subject_media (subject_id, media_id, state, score, embedding) VALUES (?, ?, ?, ?, ?)",
                               arguments: [id, mediaID, state.rawValue, Double(hit.score), hit.embedding])
            }
        }
    }
}
