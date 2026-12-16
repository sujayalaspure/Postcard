// Per-camera clock offset storage and timestamp shifting for Postcard V2.

import Foundation
import GRDB
import TLEModels

enum CameraOffsetQuery {
    static func fetchAll(_ db: Database) throws -> [String: Int] {
        var result: [String: Int] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT camera_model, offset_seconds FROM camera_offsets") {
            let model: String = row["camera_model"]
            let offset: Int = row["offset_seconds"]
            result[model] = offset
        }
        return result
    }
}

extension LibraryQueries {
    public func fetchCameraOffsets() throws -> [String: Int] {
        try readPool.read(CameraOffsetQuery.fetchAll)
    }
}

extension LibraryStore {
    public func fetchCameraOffsets() throws -> [String: Int] {
        try pool.read(CameraOffsetQuery.fetchAll)
    }

    /// Sets the signed clock offset (in seconds) for `cameraModel` and shifts existing
    /// `media.captured_local` / `captured_at` timestamps for that camera by the delta from the
    /// previously stored offset.
    public func setCameraOffset(cameraModel: String, offsetSeconds: Int) throws {
        let model = cameraModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw LibraryStoreError.invalidArgument("cameraModel must not be empty")
        }
        try pool.write { db in
            let previousOffset = try Int.fetchOne(db, sql: """
                SELECT offset_seconds FROM camera_offsets WHERE camera_model = ?
                """, arguments: [model]) ?? 0

            try db.execute(sql: """
                INSERT INTO camera_offsets (camera_model, offset_seconds)
                VALUES (?, ?)
                ON CONFLICT(camera_model) DO UPDATE SET offset_seconds = excluded.offset_seconds
                """, arguments: [model, offsetSeconds])

            let delta = offsetSeconds - previousOffset
            guard delta != 0 else { return }

            let rows = try Row.fetchAll(db, sql: """
                SELECT id, captured_local, utc_offset_min
                FROM media
                WHERE camera_model = ? AND captured_local IS NOT NULL
                """, arguments: [model])
            let updateSt = try db.cachedStatement(sql: """
                UPDATE media SET captured_local = ?, captured_at = ? WHERE id = ?
                """)
            for row in rows {
                guard let rawLocal: String = row["captured_local"],
                      let parsed = LocalDateTime(isoString: rawLocal) else { continue }
                let shifted = parsed.adding(seconds: delta)
                let utcOffsetMin: Int? = row["utc_offset_min"]
                let id: Int64 = row["id"]
                try updateSt.execute(arguments: [
                    shifted.isoString,
                    shifted.isoString(utcOffsetMinutes: utcOffsetMin),
                    id,
                ])
            }
        }
    }
}
