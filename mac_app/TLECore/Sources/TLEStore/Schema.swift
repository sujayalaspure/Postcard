import Foundation
import GRDB

/// Schema versioning. Every change goes through a new numbered migration; `PRAGMA user_version`
/// is set to the migration number inside the same transaction.
public enum LibrarySchema {
    /// The schema version produced by the latest migration.
    public static let currentVersion = 3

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

        // v2: visual index for natural-language search (frames, embeddings, scene tags).
        migrator.registerMigration("v2") { db in
            try db.execute(sql: """
                CREATE TABLE visual_index (
                  media_id         INTEGER PRIMARY KEY REFERENCES media(id) ON DELETE CASCADE,
                  size             INTEGER NOT NULL,
                  mtime            REAL NOT NULL,
                  model            TEXT NOT NULL,
                  indexer_version  INTEGER NOT NULL,
                  frame_count      INTEGER NOT NULL,
                  error            TEXT,
                  indexed_at       TEXT NOT NULL
                );

                CREATE TABLE media_frames (
                  id         INTEGER PRIMARY KEY,
                  media_id   INTEGER NOT NULL REFERENCES media(id) ON DELETE CASCADE,
                  time_sec   REAL,
                  people     INTEGER NOT NULL DEFAULT 0,
                  embedding  BLOB NOT NULL
                );
                CREATE INDEX media_frames_media ON media_frames(media_id);

                CREATE TABLE frame_tags (
                  frame_id    INTEGER NOT NULL REFERENCES media_frames(id) ON DELETE CASCADE,
                  label       TEXT NOT NULL,
                  confidence  REAL NOT NULL,
                  PRIMARY KEY (frame_id, label)
                ) WITHOUT ROWID;
                CREATE INDEX frame_tags_label ON frame_tags(label);

                PRAGMA user_version = 2;
                """)
        }

        // v3: materialized photo/video counts on places + covering indexes for timeline/place/visual queries.
        migrator.registerMigration("v3") { db in
            try db.execute(sql: """
                ALTER TABLE places ADD COLUMN photo_count INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE places ADD COLUMN video_count INTEGER NOT NULL DEFAULT 0;

                UPDATE places
                SET photo_count = COALESCE(s.photos, 0),
                    video_count = COALESCE(s.videos, 0)
                FROM (
                    SELECT place_id,
                           COALESCE(SUM(kind = 'photo'), 0) AS photos,
                           COALESCE(SUM(kind = 'video'), 0) AS videos
                    FROM media
                    WHERE place_id IS NOT NULL
                    GROUP BY place_id
                ) AS s
                WHERE places.id = s.place_id;

                CREATE INDEX IF NOT EXISTS media_place_captured_path ON media(place_id, captured_local, path);
                CREATE INDEX IF NOT EXISTS media_place_kind ON media(place_id, kind);
                CREATE INDEX IF NOT EXISTS media_captured_stats ON media(captured_local, kind, lat, lon);
                CREATE INDEX IF NOT EXISTS media_timeline ON media(captured_local, path, place_id)
                    WHERE place_id IS NOT NULL AND captured_local IS NOT NULL;
                CREATE INDEX IF NOT EXISTS visual_index_model ON visual_index(model, error);

                PRAGMA user_version = 3;
                """)
        }
        return migrator
    }
}
