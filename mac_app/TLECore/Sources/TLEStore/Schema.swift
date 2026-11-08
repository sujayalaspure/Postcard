import Foundation
import GRDB

/// Schema versioning. Every change goes through a new numbered migration; `PRAGMA user_version`
/// is set to the migration number inside the same transaction.
public enum LibrarySchema {
    /// The schema version produced by the latest migration.
    public static let currentVersion = 1

    static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE folders (
                  id            INTEGER PRIMARY KEY,
                  path          TEXT NOT NULL UNIQUE,
                  bookmark      BLOB,
                  volume_uuid   TEXT,
                  volume_name   TEXT,
                  added_at      TEXT NOT NULL,
                  last_scan_at  TEXT
                );

                CREATE TABLE places (
                  id              INTEGER PRIMARY KEY,
                  cluster_id      TEXT NOT NULL,
                  month           TEXT NOT NULL,
                  lat             REAL NOT NULL,
                  lon             REAL NOT NULL,
                  name            TEXT,
                  country         TEXT,
                  name_is_manual  INTEGER NOT NULL DEFAULT 0,
                  media_count     INTEGER NOT NULL,
                  first_captured  TEXT,
                  last_captured   TEXT,
                  UNIQUE (cluster_id, month)
                );
                CREATE INDEX places_month ON places(month);
                CREATE INDEX places_first ON places(first_captured);

                CREATE TABLE media (
                  id                INTEGER PRIMARY KEY,
                  folder_id         INTEGER REFERENCES folders(id) ON DELETE CASCADE,
                  path              TEXT NOT NULL UNIQUE,
                  kind              TEXT NOT NULL,
                  size              INTEGER NOT NULL,
                  mtime             REAL NOT NULL,
                  lat               REAL,
                  lon               REAL,
                  captured_at       TEXT,
                  captured_local    TEXT,
                  utc_offset_min    INTEGER,
                  date_source       TEXT,
                  gps_source        TEXT,
                  place_id          INTEGER REFERENCES places(id) ON DELETE SET NULL,
                  extractor_version INTEGER NOT NULL
                );
                CREATE INDEX media_folder          ON media(folder_id);
                CREATE INDEX media_place           ON media(place_id);
                CREATE INDEX media_captured        ON media(captured_local);
                CREATE INDEX media_latlon          ON media(lat, lon);

                CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);

                PRAGMA user_version = 1;
                """)
        }
        return migrator
    }
}
