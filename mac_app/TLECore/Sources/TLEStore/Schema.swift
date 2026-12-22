import Foundation
import GRDB

/// Schema versioning. Every change goes through a new numbered migration; `PRAGMA user_version`
/// is set to the migration number inside the same transaction.
public enum LibrarySchema {
    /// The schema version produced by the latest migration.
    public static let currentVersion = 6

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

        // v4: Postcard V2 additive columns, tags/offsets/routes tables, FTS5 index, and grid covering indexes.
        migrator.registerMigration("v4") { db in
            try db.execute(sql: """
                ALTER TABLE media ADD COLUMN camera_model TEXT;
                ALTER TABLE media ADD COLUMN duration_sec REAL;
                ALTER TABLE media ADD COLUMN is_favorite INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE media ADD COLUMN is_hidden INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE media ADD COLUMN manual_lat REAL;
                ALTER TABLE media ADD COLUMN manual_lon REAL;
                ALTER TABLE media ADD COLUMN location_overridden INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE media ADD COLUMN inferred_anchor_id INTEGER REFERENCES media(id) ON DELETE SET NULL;
                ALTER TABLE media ADD COLUMN inferred_delta_sec INTEGER;
                ALTER TABLE media ADD COLUMN story_text TEXT;
                ALTER TABLE media ADD COLUMN story_edited INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE media ADD COLUMN transcript_text TEXT;
                ALTER TABLE media ADD COLUMN ocr_text TEXT;
                ALTER TABLE media ADD COLUMN vlm_model TEXT;
                ALTER TABLE media ADD COLUMN audio_indexed_at TEXT;

                CREATE TABLE media_tags (
                  media_id   INTEGER NOT NULL REFERENCES media(id) ON DELETE CASCADE,
                  group_kind TEXT NOT NULL,
                  label      TEXT NOT NULL,
                  is_manual  INTEGER NOT NULL DEFAULT 0,
                  is_hidden  INTEGER NOT NULL DEFAULT 0,
                  PRIMARY KEY (media_id, group_kind, label)
                );

                CREATE TABLE camera_offsets (
                  camera_model   TEXT PRIMARY KEY,
                  offset_seconds INTEGER NOT NULL DEFAULT 0
                );

                CREATE TABLE imported_routes (
                  id            INTEGER PRIMARY KEY,
                  name          TEXT NOT NULL,
                  source_format TEXT NOT NULL,
                  trip_id       TEXT,
                  started_at    TEXT,
                  ended_at      TEXT,
                  points_json   TEXT NOT NULL
                );

                CREATE VIRTUAL TABLE media_fts USING fts5(
                  media_id UNINDEXED,
                  story_text,
                  transcript_text,
                  ocr_text,
                  tags_text,
                  place_name,
                  folder_path
                );

                CREATE TRIGGER media_fts_delete AFTER DELETE ON media BEGIN
                  DELETE FROM media_fts WHERE rowid = old.id;
                END;

                CREATE INDEX IF NOT EXISTS media_v2_timeline ON media(is_hidden, captured_local DESC, id);
                CREATE INDEX IF NOT EXISTS media_v2_camera ON media(camera_model);
                CREATE INDEX IF NOT EXISTS media_v2_gps_filter ON media(is_hidden, gps_source, location_overridden, captured_local DESC);

                PRAGMA user_version = 4;
                """)

            let existingIDs = try Int64.fetchAll(db, sql: "SELECT id FROM media")
            for id in existingIDs {
                try LibraryStore.rebuildMediaFTS(db, mediaID: id)
            }
        }

        // width / height of the media, filled in by a background backfill (0 = unreadable).
        migrator.registerMigration("v5") { db in
            try db.execute(sql: "ALTER TABLE media ADD COLUMN aspect REAL; PRAGMA user_version = 5;")
        }

        // v6: the user ("me") and the things they own, with the photos each one appears in.
        migrator.registerMigration("v6") { db in
            try db.execute(sql: """
                CREATE TABLE subjects (
                  id    INTEGER PRIMARY KEY,
                  kind  TEXT NOT NULL,
                  name  TEXT NOT NULL
                );
                INSERT INTO subjects (kind, name) VALUES ('me', '');

                CREATE TABLE region_scans (
                  media_id  INTEGER NOT NULL REFERENCES media(id) ON DELETE CASCADE,
                  kind      TEXT NOT NULL,
                  size      INTEGER NOT NULL,
                  mtime     REAL NOT NULL,
                  PRIMARY KEY (media_id, kind)
                ) WITHOUT ROWID;

                CREATE TABLE media_regions (
                  id         INTEGER PRIMARY KEY,
                  media_id   INTEGER NOT NULL REFERENCES media(id) ON DELETE CASCADE,
                  kind       TEXT NOT NULL,
                  embedding  BLOB NOT NULL
                );
                CREATE INDEX media_regions_media ON media_regions(media_id, kind);

                CREATE TABLE subject_media (
                  subject_id  INTEGER NOT NULL REFERENCES subjects(id) ON DELETE CASCADE,
                  media_id    INTEGER NOT NULL REFERENCES media(id) ON DELETE CASCADE,
                  state       TEXT NOT NULL,
                  score       REAL NOT NULL,
                  embedding   BLOB NOT NULL,
                  PRIMARY KEY (subject_id, media_id)
                );
                CREATE INDEX subject_media_media ON subject_media(media_id);

                PRAGMA user_version = 6;
                """)
        }
        return migrator
    }
}
