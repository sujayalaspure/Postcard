# Plan: Travel Location Extractor for macOS

- **Date:** 2026-11-07
- **Intent:** [intent.md](intent.md) · **PRD:** [documentation/PRD.md](../documentation/PRD.md)
- **Toolchain on this Mac:** Xcode 27.0, Swift 6.4, macOS 27.2 (arm64), Apple Development certificate

## 1. Approach

Build in two layers:

1. **`TLECore`**: a Swift package containing all non-UI logic: scanning, metadata reading,
   clustering, storage, import/export. It has its own command-line tool (`tle`) and unit tests,
   so extraction can be built and checked against reference data before any UI exists.
2. **`TravelLocationExtractor.app`**: a SwiftUI app that depends on `TLECore` and adds the map,
   gallery, filters and settings.

Data lives in a plain SQLite database with a documented schema (GRDB), not SwiftData. That way
the app, the `tle` CLI and AI agents can all read the same file. Agents get it through a
built-in MCP server, `tle mcp` (section 5).

The Python app in `python_code/` already has the corrected logic (local capture time, DJI SRT, GPS
validation, deterministic clustering, merge rules). The Swift code ports those rules rather than
re-deriving them. Python's cached results become the reference data for checking the Swift
extractor (section 8).

## 2. Repository layout

```
mac_app/
├── intent.md, plan.md
├── App/                            SwiftPM package for the SwiftUI app (feature targets + executable)
├── Makefile                        make project | build | test | run | cli
├── TLECore/                        Swift package, split into targets that build and test alone
│   ├── Package.swift
│   ├── Sources/
│   │   ├── TLEModels/              shared value types + LibraryQuerying protocol (no deps)
│   │   ├── TLEMetadata/            PhotoReader (ImageIO), VideoReader (AVFoundation),
│   │   │                           DJISRTParser, date/filename parsing, GPSValidator
│   │   ├── TLEExtraction/          FolderScanner, ExtractionEngine (TaskGroup), GPSInference,
│   │   │                           DensityClusterer, PlaceBuilder
│   │   ├── TLEStore/               GRDB schema + migrations, LibraryStore, LibraryQueries, SCHEMA.md
│   │   ├── TLEMCP/                 MCP server backed by LibraryQuerying
│   │   └── tle/                    CLI: scan, compare, bench, mcp
│   └── Tests/                      one test target per library target
└── Scripts/
    ├── fetch_exiftool.sh           downloads a pinned exiftool release into App/Resources
    └── export_reference.py         dumps python_code's cache as reference JSON
```

The app is a SwiftPM package (`App/`) with one library target per feature and a thin executable.
`Scripts/build_app.sh` builds it in release mode, assembles `Travel Location Extractor.app`
(Info.plist, binary) and signs it with the Apple Development certificate. You can open
`App/Package.swift` in Xcode to run and debug it. No XcodeGen or committed `.xcodeproj` is needed.

## 3. Architecture

```
Folders/drives ─► FolderScanner ─► ExtractionEngine (TaskGroup, ≤ N concurrent)
                                     ├─ PhotoReader     ImageIO          jpg heic dng png insp
                                     ├─ VideoReader     AVFoundation     mov mp4
                                     ├─ DJISRTParser    sidecar .SRT     DJI mp4
                                     └─ ExifToolSession -stay_open       insv (+ fallbacks)
                                   ─► LibraryStore (GRDB / SQLite, per-file cache)
                                   ─► GPS inference ─► DensityClusterer ─► Places
                                   ─► PlaceNamer (background) ─► SwiftUI views
                                                                └► tle mcp ─► AI agents
```

- **Concurrency:** Swift 6 strict concurrency. Readers are `Sendable` value types. The engine uses
  a `TaskGroup` with a concurrency limit. The default limit is 4 for USB hard drives, matching the
  Python benchmarks (4 workers ran at 55 files/s, 8 workers at 41 files/s), and is configurable in
  Settings. Cancellation is checked between files.
- **Persistence:** `LibraryStore` wraps a GRDB `DatabasePool` in WAL mode. All writes go through
  it in transactions of about 500 files, so an interrupted scan keeps its progress. The UI observes
  queries with GRDB `ValueObservation` (through GRDBQuery's `@Query` for SwiftUI), so the map
  updates live during a scan. Other processes, such as `tle mcp`, can read at the same time.
- **Progress:** the engine emits an `AsyncStream<ScanProgress>` (files done, files total, current
  folder, throughput, skipped-by-type counts) that the progress view observes.

## 4. Data model (SQLite via GRDB)

One database file: `~/Library/Application Support/Travel Location Extractor/library.sqlite`, in WAL
mode. The schema is part of the project's public surface: it's documented in
`TLECore/Sources/TLECore/Persistence/SCHEMA.md`, changed only through numbered GRDB migrations,
and recorded in `PRAGMA user_version`. Table and column names are plain snake_case, so a person, a
script or an agent can query the file directly.

```sql
CREATE TABLE folders (
  id            INTEGER PRIMARY KEY,
  path          TEXT NOT NULL UNIQUE,
  bookmark      BLOB,                 -- security-scoped bookmark (kept even unsandboxed)
  volume_uuid   TEXT,                 -- identifies the drive when it is unplugged
  volume_name   TEXT,
  added_at      TEXT NOT NULL,        -- ISO 8601
  last_scan_at  TEXT
);

CREATE TABLE places (
  id              INTEGER PRIMARY KEY,
  cluster_id      TEXT NOT NULL,      -- e.g. cluster_14.09_74.49 (stable across runs)
  month           TEXT NOT NULL,      -- 'YYYY-MM'
  lat             REAL NOT NULL,
  lon             REAL NOT NULL,
  name            TEXT,
  country         TEXT,               -- from reverse geocoding, for year stats
  name_is_manual  INTEGER NOT NULL DEFAULT 0,
  media_count     INTEGER NOT NULL,
  first_captured  TEXT,               -- local ISO 8601, for routes and timelines
  last_captured   TEXT,
  UNIQUE (cluster_id, month)
);

CREATE TABLE media (
  id                INTEGER PRIMARY KEY,
  folder_id         INTEGER REFERENCES folders(id) ON DELETE CASCADE,
  path              TEXT NOT NULL UNIQUE,
  kind              TEXT NOT NULL,    -- 'photo' | 'video'
  size              INTEGER NOT NULL,
  mtime             REAL NOT NULL,
  lat               REAL,             -- NULL when no location
  lon               REAL,
  captured_at       TEXT,             -- local wall-clock time with offset: 2025-05-03T19:23:49+05:30
  utc_offset_min    INTEGER,          -- NULL when the source has no offset
  date_source       TEXT,             -- exif_original | quicktime_creation | srt | filename | mtime | ...
  gps_source        TEXT,             -- metadata | srt | exiftool | inferred
  place_id          INTEGER REFERENCES places(id) ON DELETE SET NULL,
  extractor_version INTEGER NOT NULL  -- bump to force a re-read after extraction fixes
);
CREATE INDEX media_place    ON media(place_id);
CREATE INDEX media_captured ON media(captured_at);
CREATE INDEX media_latlon   ON media(lat, lon);

CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);  -- JSON values
```

- **Rescans:** a file is re-read when its `size`, `mtime` or `extractor_version` changes. A rescan
  loads only `(path, size, mtime, extractor_version)`, so an unchanged library costs one indexed
  read plus a `stat` per file.
- **Places** are rebuilt from `media` after each scan (clustering is deterministic). Names and
  `name_is_manual` carry over by `(cluster_id, month)`, or by the nearest old place within 3 km in
  the same month. These are the rules from `python_code/lib/merge.py`.
- **Settings** default to: cluster radius 10 km, inference window 30 min, concurrency 4,
  geocoding on, plus the selected years and months, route toggle and marker style.

## 5. MCP server for AI agents

`tle mcp` is a stdio MCP server built with the official Swift MCP SDK
(`modelcontextprotocol/swift-sdk`). It ships inside the app bundle at
`Contents/MacOS/tle`, so it needs no extra install. It opens `library.sqlite` read-only through
the same `TLECore` query API the app uses, so agents and the UI always agree.

Register it once, for example in Claude Desktop or Claude Code:

```json
{ "mcpServers": { "travel-locations": {
    "command": "/Applications/Travel Location Extractor.app/Contents/MacOS/tle",
    "args": ["mcp"] } } }
```

The app's Settings shows this snippet with a Copy button.

**Tools (read-only)**

| Tool | Arguments | Returns |
| --- | --- | --- |
| `list_places` | year?, month?, name_contains? | places with name, month, centre, counts, first/last capture |
| `search_media` | place_id?, date_from?, date_to?, near (lat, lon, radius_km)?, kind?, gps_source?, limit (≤ 500) | media rows (path, kind, time, lat/lon, sources) |
| `trip_timeline` | date_from, date_to | places in capture order with dates and the distance between them |
| `year_summary` | year | places, countries (when named), km travelled, busiest month, photo/video counts |
| `get_media` | path | one media row plus its place |
| `library_status` | none | folders, online/offline drives, last scan, totals, schema version |
| `query_sql` | sql (single `SELECT`), limit | rows; executed on a read-only connection, as an escape hatch |

**Resources:** `travel://schema` (the SCHEMA.md text) and `travel://places/{year}`, so an agent can
load the schema before writing SQL.

**Write tools (phase 5, off by default):** `rename_place(place_id, name)`, which stores a manual
name. They are enabled only by a Settings toggle, and the server also refuses
writes unless started with `--allow-writes`. This keeps your location history read-only to agents
unless you opt in.

**Privacy:** the server runs as a local subprocess of the agent's host over stdio. It opens no
network ports and returns only what's in the database: paths, times and coordinates, no image
data. Results are capped (`limit`) so a single call can't dump the whole library by accident.

## 6. Extraction rules (port of `python_code/lib/metadata.py`)

**Photos (ImageIO, `CGImageSourceCopyPropertiesAtIndex` without decoding pixels)**
- GPS: `{GPS}` Latitude/Longitude, signed using LatitudeRef/LongitudeRef.
- Date: `{Exif}` DateTimeOriginal → DateTimeDigitized → filename pattern → `{TIFF}` DateTime → file
  mtime. Keep `OffsetTimeOriginal` when present.

**Videos (AVFoundation, `AVURLAsset.load(.metadata)`)**
- GPS: `com.apple.quicktime.location.ISO6709`, falling back to the common location key.
- Date: `com.apple.quicktime.creationdate` (local time with offset) → DJI `.SRT` first-frame time →
  filename with time (DJI `DJI_YYYYMMDDHHMMSS`) → `creationDate` converted from UTC to local → mtime.
- DJI: when there is no GPS, read the first 16 KB of the sibling `.SRT` and parse
  `[latitude: …] [longitude: …]`, plus the older `GPS(lon, lat, alt)` format.

**Insta360 and fallbacks (bundled exiftool)**
- One long-lived `exiftool -stay_open True -@ -` process, started lazily and fed batches of paths.
  The GPS for `.insv` is in a trailer at the end of the file and needs `-ee`. This is measured
  during phase 1.
- `.insp` is tried with ImageIO first and goes to exiftool only if no GPS is found (PRD open item).
- Any photo or video that the native readers can't open also goes to exiftool. The scan report
  counts those files by type.

**Validation (all sources)**
- Reject NaN, out-of-range values and (0, 0). Reject dates before 1990 or more than a year in the
  future.

**Scanning**
- Skip names starting with `.` or `~` (this covers `._*` and `.DS_Store`), plus `.AAE`, `.LRF`,
  `.THM` and `.SRT` (read only as sidecars). Don't descend into `.photoslibrary` or `.app` bundles.
  Deduplicate overlapping folders by resolved path.

**GPS inference and clustering**
- Inference: a file with no GPS but a reliable date borrows the GPS of the closest-in-time
  geotagged file within 30 minutes. It does this only if the files before and after it are within
  the cluster radius of each other.
- Clustering: port `python_code/lib/clustering.py` (≈100 m cell dedup, unit-sphere grid, density
  seeding, two refinement passes). IDs come from the centre (`cluster_14.09_74.49`), so they stay
  stable across runs.

## 7. UI

| Screen | Contents |
| --- | --- |
| Sidebar | Folders (drag-and-drop or + button; online/offline badge per drive), Scan / Rescan button, year and month filters |
| Map | MapKit with one marker per place, sized by count; route polyline in date order when enabled. Starts with SwiftUI `Map`, switches to an `MKMapView` wrapper with annotation clustering if performance drops at 1,000+ places. |
| Place panel | Name (editable), month, counts, then a thumbnail grid (`QLThumbnailGenerator`, cached on disk). Opening an item uses Quick Look for photos and `AVPlayerView` inline for videos. Context menu: Reveal in Finder, Copy Path. |
| Scan progress | Sheet or toolbar item with progress bar, files/s, ETA, Cancel, and a summary when finished (located, inferred, no GPS, skipped by type). |
| Stats (P2) | Places, countries, km travelled, busiest month, for the selected year. |
| Settings | Cluster radius, inference window, concurrency, reverse geocoding on/off, cache reset; an **AI agents (MCP)** pane with the config snippet, a Copy button and the "allow write tools" toggle |

Offline drives: items whose volume isn't mounted keep their places on the map. Thumbnails show a
placeholder with an "offline" badge, and Quick Look and Finder actions are disabled.

## 8. Verifying correctness

- **Reference data:** `Scripts/export_reference.py` reads `python_code/data/.extraction_cache.json`
  (4,887 files already read by the corrected Python extractor) and writes `reference.json` with
  {path, lat, lon, local date, source}.
- **`tle compare`:** runs the Swift extractor on the same folders and reports differences: missing
  GPS, distance over 10 m, a different local day, a different month or place. The phase 1 exit bar
  is zero unexplained differences.
- **Unit tests:** with tiny fixtures for date parsing (offsets, UTC, `0000:00:00`), ISO 6709 strings,
  both SRT formats, GPS validation, filename dates, clustering order-independence and the date line,
  and the inference guard.
- **Benchmarks:** `tle bench` reports files per second on a given folder, for comparison with the
  Python numbers (Puri: 335 files in 7.7 s; full 2025: 2,142 files in 93 s cold).

You'll run scans and benchmarks against the real drives yourself. The plan doesn't assume I can
run extraction on your library.

## 9. Phases

| Phase | Work | Exit criteria |
| --- | --- | --- |
| **1. Core package** ✅ code done | `TLECore` scanner, readers, SRT parser, date/GPS rules, clustering, inference, GRDB store + query API, SCHEMA.md, `tle` CLI (`scan`, `compare`, `bench`), unit tests. (A first read-only MCP server was also written, then paused; see phase 5.) | `swift test` passes. `tle compare` matches the Python reference on trips/2025 and North_east. At most 0.04 s per file on a cold scan. |
| **2. Full map app** (in progress) | SwiftUI app with every v1 feature except Insta360: folders (picker, drag-and-drop, bookmarks, offline drives), scan with live progress/cancel, MapKit places sized by count, year/month filters (persisted), route polyline, place panel + thumbnail gallery, Quick Look, inline video, Reveal in Finder, place names (geocoded in the background + manual rename), JSON export/import, legacy `travel_data.json` importer (keeps names), year stats, settings. Built as a SwiftPM package (`App/`) and bundled into a signed `.app` by `Scripts/build_app.sh`, so XcodeGen isn't needed. | The full library is visible on the map and updates live during a scan. Rescanning unchanged folders takes under 15 s. Python data imported with place names. Day-to-day parity with the web app, so the Python app can retire. |
| ~~**3. Insta360**~~ | Dropped: Insta360 files have no usable GPS. `.insv`/`.insp` are hidden from the place gallery. | — |
| **4. Release polish** | App icon, signed release build, notarization notes (needs a Developer ID certificate) | A signed `.app` runs after drag-and-drop install |
| **5. MCP for AI agents** ✅ code done | `tle mcp` ships in the app bundle (`Contents/MacOS/tle`, built and signed by `Scripts/build_app.sh`). Settings → AI Agents shows Claude Desktop / Claude Code snippets with Copy. Opt-in `rename_place` needs both `--allow-writes` and the Settings switch (`mcp_allow_writes`, checked on every call). The app reloads when it comes to the front, so agent renames show up. | `tle mcp` answers `list_places`/`search_media` against the real library (MCP Inspector); writes only when enabled |

Each phase ends with a commit (or PR) you review before the next starts.

## 10. Risks specific to this plan

| Risk | Mitigation |
| --- | --- |
| GRDB is a third-party dependency, and the PRD names SwiftData | GRDB is mature, MIT-licensed and pinned to an exact version in `Package.swift`. All database access goes through `LibraryStore`, so the storage choice stays contained. We chose it over SwiftData because SwiftData's internal Core Data schema (`ZMEDIA`, `Z_PK`, dates since 2001) isn't safe for agents or scripts to read, and it's slower for 14k+ inserts. |
| An agent reads the database during a scan | WAL mode gives readers a consistent snapshot. `tle mcp` opens read-only and never blocks the app's writer. |
| Schema changes break agent queries | Changes go through numbered migrations, `PRAGMA user_version` and `library_status` report the version, and `SCHEMA.md` is served as an MCP resource. Agents should use the typed tools; `query_sql` is the escape hatch. |
| `CLGeocoder` is deprecated on macOS 26+ | `PlaceNamer` uses `MKReverseGeocodingRequest` when available (macOS 26+) and `CLGeocoder` on 14–15, behind one protocol. One request per place, about 1/s. |
| AVFoundation misses some MP4 GPS that exiftool sees | `tle compare` surfaces these. Unreadable or no-GPS videos from non-DJI cameras can go to `ExifToolSession`. |
| INSV GPS reading is slow (trailer, `-ee`) | INSV only, in batch mode, with its own concurrency limit. Measured in phase 5. |
| Unsigned helper (Perl exiftool) blocked by Gatekeeper | It's a script run through `/usr/bin/perl`, not a separate signed binary. It's included in the app's code-signing resources. |

## 11. Still open (I'll ask when we get there)

- Whether a 10 km radius suits treks as well as cities, or should adapt to point density (decide
  after seeing phase 2 maps).
- App icon and colours.
- Whether to delete `python_code/` after phase 4 or keep it archived.
