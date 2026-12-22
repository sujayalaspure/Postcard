# Travel Location Extractor: database schema

File: `~/Library/Application Support/Postcard/library.sqlite` (SQLite, WAL mode).
Schema version: `PRAGMA user_version` (currently **6**). It changes only through numbered migrations.
Open it read-only; the app is the only writer. Column names are plain snake_case.

Conventions:

- **Local time**: capture times are the wall-clock time where the photo was taken, with no timezone
  conversion. Group by day/month with `captured_local`, not `captured_at`.
- **Coordinates**: decimal degrees (WGS84). `lat` in -90...90, `lon` in -180...180. NULL when unknown.
- **Distances**: kilometres. **Sizes**: bytes. **mtime**: seconds since 1970 (UTC, fractional).
- **Booleans**: integers 0 / 1.
- **Paths**: absolute POSIX paths of files on disk (external drives may be offline).

## Table `folders`

Folders the user added to the library.

| column | type | meaning |
| --- | --- | --- |
| id | INTEGER PK | |
| path | TEXT, unique | absolute folder path, no trailing slash |
| bookmark | BLOB | security-scoped bookmark data (opaque; ignore) |
| volume_uuid | TEXT | volume identifier, to recognise a drive when unplugged |
| volume_name | TEXT | volume display name, e.g. `Travel SSD` |
| added_at | TEXT | UTC ISO 8601, `2025-05-03T13:53:49Z` |
| last_scan_at | TEXT | UTC ISO 8601, NULL if never scanned |

## Table `places`

A cluster of media for one month: one marker on the map. Rebuilt after every scan.
Unique on `(cluster_id, month)`.

| column | type | meaning |
| --- | --- | --- |
| id | INTEGER PK | changes when places are rebuilt; do not store long-term |
| cluster_id | TEXT | stable id derived from the centre, e.g. `cluster_14.09_74.49` |
| month | TEXT | `YYYY-MM` of the capture (local time) |
| lat, lon | REAL | centre: mean of the month's member coordinates |
| name | TEXT | place name, NULL until reverse-geocoded or renamed |
| country | TEXT | country name, NULL if unknown |
| name_is_manual | INTEGER | 1 if the user typed the name (never overwritten by geocoding) |
| media_count | INTEGER | number of media rows with this `place_id` |
| photo_count | INTEGER | number of photo rows with this `place_id` |
| video_count | INTEGER | number of video rows with this `place_id` |
| first_captured, last_captured | TEXT | local time `YYYY-MM-DDTHH:MM:SS` of the earliest / latest member |

## Table `media`

One row per photo or video file with its extracted GPS and capture time (the per-file cache).

| column | type | meaning |
| --- | --- | --- |
| id | INTEGER PK | |
| folder_id | INTEGER | FK `folders(id)`, rows are deleted with their folder |
| path | TEXT, unique | absolute file path |
| kind | TEXT | `photo` or `video` |
| size | INTEGER | file size in bytes |
| mtime | REAL | file modification time, seconds since 1970 |
| lat, lon | REAL | coordinates, NULL when the file has no location |
| captured_at | TEXT | local wall time with UTC offset when known: `2025-05-03T19:23:49+05:30`; without offset when unknown; NULL if no date |
| captured_local | TEXT | the same wall time without offset: `2025-05-03T19:23:49`. **Use this for ordering, ranges and grouping** (string comparison works) |
| utc_offset_min | INTEGER | UTC offset in minutes (`330` = +05:30), NULL when the source has none |
| date_source | TEXT | where the time came from, see below |
| gps_source | TEXT | where lat/lon came from, see below; NULL when no coordinates |
| place_id | INTEGER | FK `places(id)`, NULL if the file is in no place; set NULL when the place goes away |
| extractor_version | INTEGER | version of the extraction rules that produced the row |
| camera_model | TEXT | camera make/model identifier, NULL if unknown |
| duration_sec | REAL | video duration in seconds, NULL for photos or unknown |
| is_favorite | INTEGER | 1 if favourited by the user, else 0 |
| is_hidden | INTEGER | 1 if hidden from default library grid, else 0 |
| manual_lat, manual_lon | REAL | user-overridden coordinates when `location_overridden = 1`, else NULL |
| location_overridden | INTEGER | 1 if user manually moved or cleared the location, else 0 |
| inferred_anchor_id | INTEGER | FK `media(id)` (`ON DELETE SET NULL`), the anchor item whose GPS was borrowed |
| inferred_delta_sec | INTEGER | signed time delta in seconds from `inferred_anchor_id` |
| story_text | TEXT | VLM-generated or user-edited scene description |
| story_edited | INTEGER | 1 if `story_text` was edited by the user, else 0 |
| transcript_text | TEXT | local speech transcript (WhisperKit), NULL if none |
| ocr_text | TEXT | detected on-screen/sign text (Vision OCR), NULL if none |
| vlm_model | TEXT | identifier of the VLM model that produced `story_text` |
| audio_indexed_at | TEXT | UTC ISO 8601 when audio/speech indexing completed |

`kind`: `photo`, `video`.

`date_source` values, roughly in order of trust:

| value | meaning |
| --- | --- |
| exifOriginal | EXIF DateTimeOriginal |
| exifDigitized | EXIF DateTimeDigitized |
| quicktimeCreation | `com.apple.quicktime.creationdate` (local time + offset) |
| srt | DJI .SRT sidecar first-frame time |
| filename | date parsed from the file name (e.g. `DJI_20250503191149`) |
| quicktimeUTC | QuickTime creation date in UTC, converted to local |
| tiffDateTime | TIFF DateTime (last edit time; less reliable) |
| exiftool | read by the exiftool fallback |
| mtime | file modification time (last resort; unreliable) |

`gps_source` values:

| value | meaning |
| --- | --- |
| metadata | EXIF GPS (photos) or QuickTime ISO 6709 location (videos) |
| srt | DJI .SRT sidecar |
| exiftool | exiftool fallback (Insta360 etc.) |
| inferred | borrowed from the closest-in-time geotagged file; less exact |

## Table `settings`

`key TEXT PRIMARY KEY`, `value TEXT` (JSON). App preferences; not interesting for queries.

## Table `visual_index`

One row per media file the visual indexer (`tle index`) has processed, for natural-language search.
A file is re-indexed when its size/mtime no longer match, or the model/indexer version changes.

| column | type | meaning |
| --- | --- | --- |
| media_id | INTEGER PK | FK `media(id)`, deleted with the media row |
| size, mtime | INTEGER, REAL | the file's size and mtime when it was indexed |
| model | TEXT | embedding model, e.g. `mobileclip-s0` |
| indexer_version | INTEGER | version of the sampling/tagging rules |
| frame_count | INTEGER | rows in `media_frames` for this file (0 when it failed) |
| error | TEXT | why analysis failed, NULL on success |
| indexed_at | TEXT | UTC ISO 8601 |

## Table `media_frames`

Analysed frames: one per photo, one every ~2 s per video with near-duplicate frames dropped.

| column | type | meaning |
| --- | --- | --- |
| id | INTEGER PK | |
| media_id | INTEGER | FK `media(id)`, deleted with the media row |
| time_sec | REAL | seconds from the start of the video; NULL for photos |
| people | INTEGER | people detected in the frame (Vision) |
| embedding | BLOB | 512 little-endian float16 values, unit length (MobileCLIP image embedding). Not useful from SQL; `tle search` compares it with the embedded query text |

## Table `frame_tags`

Scene labels from Vision's image classifier (about 1,300 labels such as `road`, `beach`, `mountain`,
`sunset_sunrise`, `people`), confidence ≥ 0.25, at most 10 per frame. Primary key `(frame_id, label)`.

| column | type | meaning |
| --- | --- | --- |
| frame_id | INTEGER | FK `media_frames(id)` |
| label | TEXT | Vision label identifier, lowercase with underscores |
| confidence | REAL | 0...1 |

## Table `media_tags`

Per-media V2 tags (user keywords, VLM actions, picture tags, and sound tags). Primary key `(media_id, group_kind, label)`.

| column | type | meaning |
| --- | --- | --- |
| media_id | INTEGER | FK `media(id)`, deleted with the media row |
| group_kind | TEXT | `keyword`, `action`, `picture`, or `sound` |
| label | TEXT | tag text |
| is_manual | INTEGER | 1 if added by the user, else 0 |
| is_hidden | INTEGER | 1 if dismissed/hidden by the user, else 0 |

## Table `camera_offsets`

Signed per-camera clock drift adjustments applied before GPS inference and route ordering.

| column | type | meaning |
| --- | --- | --- |
| camera_model | TEXT PK | camera model string matching `media.camera_model` |
| offset_seconds | INTEGER | signed clock offset in seconds (default 0) |

## Table `imported_routes`

Imported GPX or Google Timeline tracks for overlay rendering and trip pairing.

| column | type | meaning |
| --- | --- | --- |
| id | INTEGER PK | |
| name | TEXT | route display name |
| source_format | TEXT | e.g. `gpx`, `timeline_json` |
| trip_id | TEXT | optional associated trip identifier |
| started_at | TEXT | optional start timestamp |
| ended_at | TEXT | optional end timestamp |
| points_json | TEXT | JSON array of route coordinates/timestamps |

## Virtual table `media_fts`

FTS5 full-text index synced per `media` item across VLM story, transcript, OCR, visible tags, place name, and folder path.

| column | type | meaning |
| --- | --- | --- |
| media_id | UNINDEXED | matches `media.id` (also stored as FTS5 `rowid`) |
| story_text | TEXT | VLM or user-edited story text |
| transcript_text | TEXT | speech transcript text |
| ocr_text | TEXT | OCR text |
| tags_text | TEXT | space-separated non-hidden tags |
| place_name | TEXT | associated `places.name` |
| folder_path | TEXT | parent directory path of `media.path` |

## Tables `subjects`, `subject_media`

The user and the things they own (their bike, car, helmet), and the photos each appears in.
`subjects`: `id`, `kind` (`me` or `thing`), `name`. There is exactly one `me` row.

`subject_media`, primary key `(subject_id, media_id)`:

| column | type | meaning |
| --- | --- | --- |
| subject_id, media_id | INTEGER | FKs, deleted with either side |
| state | TEXT | `example` (tagged by the user), `match` (found automatically), `confirmed`, `suggested` (not reviewed yet), `rejected` (user said no) |
| score | REAL | similarity to the closest example, 0-1 |
| embedding | BLOB | the matched face or object. Not useful from SQL |

The subject is in the photo when `state IN ('example', 'match', 'confirmed')`.

`region_scans` and `media_regions` cache the faces (`kind = 'face'`) and object crops
(`kind = 'object'`) of scanned photos; not interesting for queries.

## Indexes

`media(path)` unique, `media(folder_id)`, `media(place_id)`, `media(captured_local)`,
`media(lat, lon)`, `media(place_id, captured_local, path)`, `media(place_id, kind)`,
`media(captured_local, kind, lat, lon)`, `media(captured_local, path, place_id)` (partial),
`media(is_hidden, captured_local DESC, id)`, `media(camera_model)`,
`media(is_hidden, gps_source, location_overridden, captured_local DESC)`,
`places(cluster_id, month)` unique, `places(month)`, `places(first_captured)`,
`media_frames(media_id)`, `frame_tags(label)`, `visual_index(model, error)`.

## Example queries

Places in a month, busiest first:

```sql
SELECT id, name, country, lat, lon, media_count, first_captured, last_captured
FROM places WHERE month = '2025-05' ORDER BY media_count DESC;
```

Media near a point (about 5 km around 15.30, 73.90; bounding box, then check distance yourself or
accept a square):

```sql
SELECT path, kind, captured_at, lat, lon FROM media
WHERE lat BETWEEN 15.255 AND 15.345 AND lon BETWEEN 73.853 AND 73.947
ORDER BY captured_local LIMIT 100;
```

Timeline of a trip (places in the order visited):

```sql
SELECT id, month, name, country, first_captured, last_captured, media_count
FROM places WHERE first_captured >= '2025-05-01T00:00:00' AND first_captured <= '2025-05-31T23:59:59'
ORDER BY first_captured;
```

Photos and videos per day for a month:

```sql
SELECT substr(captured_local, 1, 10) AS day, kind, COUNT(*) AS n FROM media
WHERE captured_local >= '2025-05-01' AND captured_local < '2025-06-01'
GROUP BY day, kind ORDER BY day;
```

Files in a place with their place name:

```sql
SELECT m.path, m.captured_at, p.name FROM media m JOIN places p ON p.id = m.place_id
WHERE p.id = 42 ORDER BY m.captured_local;
```

Files without any location:

```sql
SELECT path, captured_at FROM media WHERE lat IS NULL ORDER BY captured_local LIMIT 100;
```

Videos with a beach scene, and the moment it appears:

```sql
SELECT m.path, f.time_sec, t.confidence FROM frame_tags t
JOIN media_frames f ON f.id = t.frame_id JOIN media m ON m.id = f.media_id
WHERE t.label = 'beach' AND m.kind = 'video' ORDER BY t.confidence DESC LIMIT 50;
```

Prefer the typed tools (`list_places`, `search_media`, `trip_timeline`, ...) when they fit; use SQL for the rest.
