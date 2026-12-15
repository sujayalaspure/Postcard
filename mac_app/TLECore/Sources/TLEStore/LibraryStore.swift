import Foundation
import GRDB
import TLEModels

/// A folder the user added to the library.
public struct FolderRecord: Sendable, Hashable {
    public var id: Int64
    public var path: String
    public var bookmark: Data?
    public var volumeUUID: String?
    public var volumeName: String?
    public var addedAt: String          // UTC ISO 8601
    public var lastScanAt: String?      // UTC ISO 8601

    public init(id: Int64, path: String, bookmark: Data?, volumeUUID: String?, volumeName: String?,
                addedAt: String, lastScanAt: String?) {
        self.id = id; self.path = path; self.bookmark = bookmark; self.volumeUUID = volumeUUID
        self.volumeName = volumeName; self.addedAt = addedAt; self.lastScanAt = lastScanAt
    }

    init(row: Row) {
        id = row["id"]; path = row["path"]; bookmark = row["bookmark"]; volumeUUID = row["volume_uuid"]
        volumeName = row["volume_name"]; addedAt = row["added_at"]; lastScanAt = row["last_scan_at"]
    }
}

/// The read/write side of the library database (SQLite in WAL mode, through GRDB).
///
/// All methods are synchronous and block the calling thread while SQLite works; call them from a
/// background task. Writes are serialized by GRDB's single writer, readers (including other
/// processes opening `LibraryQueries`) are never blocked thanks to WAL.
public final class LibraryStore: Sendable {
    public let url: URL
    let pool: DatabasePool

    private static let jsonEncoder = JSONEncoder()
    private static let jsonDecoder = JSONDecoder()

    /// Opens (creating and migrating if needed) the database at `url`. Missing parent
    /// directories are created.
    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        var config = Configuration()
        config.foreignKeysEnabled = true
        config.busyMode = .timeout(10)
        config.prepareDatabase { db in
            if !db.configuration.readonly {
                try db.execute(sql: "PRAGMA synchronous = NORMAL")
            }
            try db.execute(sql: """
                PRAGMA cache_size = -64000;
                PRAGMA temp_store = MEMORY;
                PRAGMA mmap_size = 268435456;
                """)
        }
        let pool = try DatabasePool(path: url.path, configuration: config)
        try LibrarySchema.makeMigrator().migrate(pool)
        self.pool = pool
        self.url = url
    }

    /// `~/Library/Application Support/Travel Location Extractor/library.sqlite`; the directory is created.
    public static func defaultURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let dir = support.appendingPathComponent("Travel Location Extractor", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.sqlite")
    }

    /// Opens the default library location.
    public static func openDefault() throws -> LibraryStore {
        try LibraryStore(url: defaultURL())
    }

    /// A store backed by a fresh file in the temporary directory (WAL needs a real file, so there is
    /// no in-memory mode). The file is not deleted automatically.
    public static func temporary() throws -> LibraryStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tle-\(UUID().uuidString)", isDirectory: true)
        return try LibraryStore(url: dir.appendingPathComponent("library.sqlite"))
    }

    /// A read-only query object on the same file (its own connections).
    public func makeQueries() throws -> LibraryQueries {
        try LibraryQueries(url: url)
    }

    /// The `PRAGMA user_version` of the database.
    public func schemaVersion() throws -> Int {
        try pool.read { try Int.fetchOne($0, sql: "PRAGMA user_version") ?? 0 }
    }

    // MARK: - Folders

    /// Adds a folder, or updates bookmark/volume info if the path is already registered.
    @discardableResult
    public func addFolder(path: String, bookmark: Data? = nil, volumeUUID: String? = nil,
                          volumeName: String? = nil) throws -> FolderRecord {
        let path = normalizedFolderPath(path)
        return try pool.write { db in
            try db.execute(sql: """
                INSERT INTO folders (path, bookmark, volume_uuid, volume_name, added_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(path) DO UPDATE SET
                  bookmark    = COALESCE(excluded.bookmark, bookmark),
                  volume_uuid = COALESCE(excluded.volume_uuid, volume_uuid),
                  volume_name = COALESCE(excluded.volume_name, volume_name)
                """, arguments: [path, bookmark, volumeUUID, volumeName, Timestamps.iso(Date())])
            let row = try Row.fetchOne(db, sql: "SELECT * FROM folders WHERE path = ?", arguments: [path])!
            return FolderRecord(row: row)
        }
    }

    /// Updates a folder's bookmark, volume info and/or last scan time (nil arguments are left unchanged).
    public func updateFolder(path: String, bookmark: Data? = nil, volumeUUID: String? = nil,
                             volumeName: String? = nil, lastScanAt: Date? = nil) throws {
        let path = normalizedFolderPath(path)
        try pool.write { db in
            try db.execute(sql: """
                UPDATE folders SET
                  bookmark     = COALESCE(?, bookmark),
                  volume_uuid  = COALESCE(?, volume_uuid),
                  volume_name  = COALESCE(?, volume_name),
                  last_scan_at = COALESCE(?, last_scan_at)
                WHERE path = ?
                """, arguments: [bookmark, volumeUUID, volumeName, lastScanAt.map(Timestamps.iso), path])
            if db.changesCount == 0 { throw LibraryStoreError.folderNotFound(path) }
        }
    }

    /// Removes a folder and (by cascade) its media; places left without media are deleted and
    /// the remaining places' counts refreshed.
    public func removeFolder(path: String) throws {
        let path = normalizedFolderPath(path)
        try pool.write { db in
            try db.execute(sql: "DELETE FROM folders WHERE path = ?", arguments: [path])
            try Self.refreshPlaceStats(db)
        }
    }

    public func folders() throws -> [FolderRecord] {
        try pool.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM folders ORDER BY path").map(FolderRecord.init(row:))
        }
    }

    // MARK: - Settings

    public func settingJSON(_ key: String) throws -> String? {
        try pool.read { try String.fetchOne($0, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key]) }
    }

    public func setSettingJSON(_ key: String, _ json: String) throws {
        try pool.write { db in
            try db.execute(sql: """
                INSERT INTO settings (key, value) VALUES (?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """, arguments: [key, json])
        }
    }

    public func setting<T: Decodable>(_ key: String, as type: T.Type = T.self) throws -> T? {
        guard let json = try settingJSON(key) else { return nil }
        return try Self.jsonDecoder.decode(T.self, from: Data(json.utf8))
    }

    public func setSetting<T: Encodable>(_ key: String, _ value: T) throws {
        let data = try Self.jsonEncoder.encode(value)
        try setSettingJSON(key, String(decoding: data, as: UTF8.self))
    }

    public func removeSetting(_ key: String) throws {
        try pool.write { try $0.execute(sql: "DELETE FROM settings WHERE key = ?", arguments: [key]) }
    }

    // MARK: - Shared helpers

    /// Recomputes media_count / photo_count / video_count / first / last for every place from
    /// `media` in a single grouped pass, and deletes places that no longer have any media.
    static func refreshPlaceStats(_ db: Database) throws {
        try db.execute(sql: """
            DELETE FROM places
            WHERE NOT EXISTS (SELECT 1 FROM media m WHERE m.place_id = places.id);

            UPDATE places
            SET media_count    = s.total,
                photo_count    = s.photos,
                video_count    = s.videos,
                first_captured = COALESCE(s.first_c, places.first_captured),
                last_captured  = COALESCE(s.last_c, places.last_captured)
            FROM (
                SELECT place_id,
                       COUNT(*) AS total,
                       COALESCE(SUM(kind = 'photo'), 0) AS photos,
                       COALESCE(SUM(kind = 'video'), 0) AS videos,
                       MIN(captured_local) AS first_c,
                       MAX(captured_local) AS last_c
                FROM media
                WHERE place_id IS NOT NULL
                GROUP BY place_id
            ) AS s
            WHERE places.id = s.place_id;
            """)
    }
}
