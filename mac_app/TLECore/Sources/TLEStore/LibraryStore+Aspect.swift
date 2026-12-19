import Foundation
import TLEModels
import GRDB

extension LibraryStore {
    /// Items whose aspect ratio is not stored yet, oldest id first, after `afterID`.
    public func mediaMissingAspect(afterID: Int64, limit: Int) throws -> [(id: Int64, path: String, kind: MediaKind)] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT id, path, kind FROM media WHERE aspect IS NULL AND id > ? ORDER BY id LIMIT ?",
                             arguments: [afterID, limit]).map {
                (id: $0["id"], path: $0["path"], kind: MediaKind(rawValue: $0["kind"]) ?? .photo)
            }
        }
    }

    /// Stores aspect ratios (0 marks an unreadable file so it is not retried).
    public func setAspects(_ values: [(id: Int64, aspect: Double)]) throws {
        guard !values.isEmpty else { return }
        try pool.write { db in
            let st = try db.cachedStatement(sql: "UPDATE media SET aspect = ? WHERE id = ?")
            for v in values { try st.execute(arguments: [v.aspect, v.id]) }
        }
    }
}
