# Year Recap — Native macOS App PRD

- **Status:** Draft
- **Date:** 2026-11-07
- **Author:** Sujay

Year Recap becomes a native macOS app that turns a year of trip photos and videos into an accurate, browsable travel map. It replaces today's Python/Flask web app.

## 1. Overview and problem

Year Recap scans trip folders on external drives, reads GPS and capture dates from each photo and video, groups them into places by month, and shows them on a map with a gallery. Today it is a Python/Flask server with an HTML/JS UI served at `localhost:5001`.

The current app has four problems:

- **Slow.** Files are processed one at a time, about 0.1 s each (17 s for 166 files in the Murudeshwar folder).
  - Each video starts 4 ffprobe/exiftool processes.
  - 3,972 macOS `._` sidecar files are scanned as if they were media.
- **Inaccurate.**
  - Video dates use UTC instead of local time (5.5 h off in India).
  - Photos can be dated by their last edit instead of capture, because the code reads the base-IFD `DateTime` tag instead of `DateTimeOriginal`.
  - Cluster IDs from cached and new files collide, which merges different places.
- **Incomplete.** These files are not supported:
  - 619 Insta360 `.insv` videos.
  - 173 Insta360 `.insp` photos.
  - DJI drone videos, whose GPS exists only in 300 `.SRT` sidecar files.
- **Not a Mac app.**
  - It needs a venv, Homebrew ffmpeg and exiftool, and a browser tab.
  - The py2app bundle is 100 MB or more and hard to share.

## 2. Goals and non-goals

### Goals

1. Extract a full year's library (about 14k media files, 1.7 TB) at least 10× faster than today, using all CPU cores.
2. Place every geotagged file in the correct month, day and place: local capture time, no merged clusters.
3. Cover every format in the library, including DJI drone video and Insta360.
4. Ship as one signed, notarized `.app` with no Python, Homebrew or browser needed.
5. Keep today's features: map, gallery, month/year filters, routes, import/export, Open in Finder.

### Non-goals (v1)

- Windows, Linux, iOS or a web version.
- Editing photos or writing metadata back to files.
- Cloud sync, sharing or multi-user features.
- Face or object recognition.

## 3. Users and use cases

The primary user is a Mac-based traveller who shoots on an iPhone, a DJI drone and an Insta360, and keeps trips in dated folders on external drives.

- **Build the year's recap.** Add trip folders, run extraction once, and see every place visited by month.
- **Relive a trip.** Pick a month or a place, browse its photos and videos, and play clips inline.
- **Trace the route.** Show the path between places in date order.
- **Add new trips.** Plug in a drive, rescan, and process only new or changed files.
- **Find the original.** Jump from any photo to its file in Finder.
- **Back up or move.** Export the recap and import it on another Mac.

## 4. Functional requirements

| ID | Area | Requirement | Priority |
| --- | --- | --- | --- |
| F1 | Library | Add folders by picker or drag-and-drop. Remember access to external drives across launches (security-scoped bookmarks). | P0 |
| F2 | Scanning | Walk folders recursively. Skip `._*` sidecars, `.DS_Store`, `.AAE` and other non-media files. | P0 |
| F3 | Extraction | Read GPS and capture date from photos and videos in parallel, with live progress and cancel. | P0 |
| F4 | Extraction | Use local capture time: EXIF `DateTimeOriginal` + `OffsetTimeOriginal` for photos, QuickTime creation date with timezone for videos. | P0 |
| F5 | Extraction | Reject invalid GPS: (0, 0), NaN and out-of-range values. | P0 |
| F6 | Incremental | Cache results per file (path, size, mtime) and process only new or changed files on rescan. Version the cache so extraction fixes trigger a re-read. | P0 |
| F7 | Clustering | Group points into places with a configurable radius (default 10 km). Results are the same regardless of file order, and cluster IDs stay stable across runs. | P0 |
| F8 | Map | MapKit map with one marker per place, sized by photo count. Selecting a marker opens its gallery. | P0 |
| F9 | Gallery | Thumbnail grid per place and month, Quick Look for photos, inline video playback (AVKit). | P0 |
| F10 | Filters | Filter by year and month. The selection persists between launches. | P0 |
| F11 | Routes | Draw a chronological route between places, with an on/off toggle. | P1 |
| F12 | Place names | Reverse-geocode each place once and cache the name. Allow manual rename. | P1 |
| F13 | Finder | Reveal any file in Finder. | P1 |
| F14 | Import/export | Export the recap as JSON and import it. Import today's `travel_data.json`. | P1 |
| F15 | Drives | Show photos from an unplugged drive as offline, keeping their places on the map. | P1 |
| F16 | Stats | Year summary: places, countries, km travelled, busiest month. | P2 |

## 5. Media format coverage

Apple's frameworks cover about 87% of the library. DJI drone video needs a small `.SRT` parser, and Insta360 needs exiftool as a bundled helper.

Counts are from `/Volumes/Elements/trips`, excluding `._` sidecars.

| Format | Files | Reader | GPS source | Status |
| --- | --- | --- | --- | --- |
| JPG / JPEG | 5,136 | ImageIO | EXIF GPS | Native |
| MOV (mostly iPhone) | 3,372 | AVFoundation | QuickTime ISO 6709 location | Native |
| HEIC | 3,057 | ImageIO | EXIF GPS | Native |
| MP4 (DJI, others) | 927 | AVFoundation + SRT parser | DJI: `.SRT` sidecar (300 files). Others: QuickTime metadata if present | Custom parser |
| INSV (Insta360 video) | 619 | Bundled exiftool | Insta360 trailer | Helper |
| DNG (DJI RAW) | 386 | ImageIO | EXIF GPS (verified on samples) | Native |
| INSP (Insta360 photo) | 173 | ImageIO, exiftool fallback | EXIF GPS | Verify |
| PNG / BMP / GIF | 110 | ImageIO | Usually none | Native |

Today's app supports none of the INSV, INSP or DJI SRT files, so about 1,100 files gain coverage.

The DJI `.SRT` format is one entry per frame. The first entry is enough to place the clip:

```
[latitude: 14.093907] [longitude: 74.483353] [rel_alt: 5.500 abs_alt: 88.545]
```

## 6. Non-functional requirements

| Area | Requirement |
| --- | --- |
| Speed, first scan | 14k files in under 10 minutes from a USB 3 HDD. Today it's about 0.1 s per file, roughly 25 minutes. |
| Speed, rescan | An unchanged library rescans in under 15 s. |
| Accuracy | 100% of files that exiftool can geotag are geotagged. The capture day matches exiftool's local date for every file. |
| Responsiveness | The UI never blocks during extraction, and the map stays smooth with 1,000+ places. |
| Privacy | All processing is local. Only reverse geocoding goes over the network, and it can be turned off. |
| Storage | SQLite (SwiftData) in Application Support, with no full-file rewrites on save. |
| Platform | macOS 14 or later, Apple silicon and Intel. |
| Distribution | A signed, notarized `.app` under 20 MB, excluding the exiftool helper. |

## 7. Technical approach and architecture

| Layer | Technology | Replaces |
| --- | --- | --- |
| UI | SwiftUI, MapKit, AVKit, Quick Look | Flask templates + HTML/JS + Leaflet/folium |
| Scanner | `FileManager` enumerator, skips `._*` | `Path.rglob` |
| Photo metadata | ImageIO (`CGImageSourceCopyPropertiesAtIndex`) | Pillow + pillow-heif |
| Video metadata | AVFoundation (`AVURLAsset.load(.metadata)`) | ffprobe + exiftool subprocesses |
| Drone GPS | Swift `.SRT` parser | none (unsupported) |
| Insta360 | Bundled exiftool, batch `-stay_open` mode | none (unsupported) |
| Concurrency | Swift `TaskGroup`, bounded to the core count | sequential loop |
| Clustering | Deterministic density-seeded clustering on a spatial grid | order-dependent greedy pass |
| Geocoding | `CLGeocoder`, one call per place, cached | Nominatim via geopy |
| Storage | SwiftData (SQLite) | `travel_data.json` + `.extraction_cache.json` |

Data flow:

```mermaid
flowchart LR
    A[Folders / drives] --> B[Scanner<br/>skip ._ sidecars]
    B --> C{File type}
    C -->|photo| D[ImageIO]
    C -->|video| E[AVFoundation]
    C -->|DJI MP4| F[SRT parser]
    C -->|INSV| G[exiftool helper]
    D & E & F & G --> H[(SwiftData cache<br/>path+size+mtime)]
    H --> I[Clustering]
    I --> J[CLGeocoder<br/>place names]
    J --> K[SwiftUI: Map · Gallery · Filters · Routes]
```

Clustering approach (F7):

1. Collect all points, then deduplicate to ~100 m grid cells with weights.
2. Seed a place at the densest remaining cell, then assign every point within the radius to it.
3. Repeat until all points are assigned.
4. Assign each point to its nearest centre, and set the final centre to the weighted mean.
5. Derive the cluster ID from the rounded centre (for example `cluster_14.094_74.486`), so it stays stable across runs.

## 8. Success metrics

| Metric | Today | Target |
| --- | --- | --- |
| Seconds per file, first scan | ~0.10 | ≤ 0.04 |
| Full library first scan | ~25 min (estimate) | < 10 min |
| Unchanged rescan | minutes (JSON load + stat) | < 15 s |
| Geotagged files vs exiftool baseline | misses INSV, INSP and DJI video | 100% |
| Files on the wrong local day | all non-UTC videos at risk | 0 |
| Places wrongly merged | collisions on every rescan | 0 |
| Install steps | venv + Homebrew + run script | drag to Applications |

## 9. Milestones

| Phase | Scope | Exit criteria |
| --- | --- | --- |
| 0. Fix the Python baseline | Fix dates, sidecars, clustering and parallelism in the current app (in progress) | Produces correct reference data to validate against |
| 1. Extraction core (Swift package) | Scanner, ImageIO, AVFoundation, SRT parser, cache, clustering. CLI test harness | Matches the exiftool baseline on the full library and meets speed targets |
| 2. App shell + map | SwiftUI app, folder access, MapKit places, progress UI | Full library visible on the map |
| 3. Gallery + filters | Thumbnails, Quick Look, video playback, year/month filters, Finder reveal | Feature parity with the web UI for daily use |
| 4. Routes, names, import | Routes, CLGeocoder names, `travel_data.json` import, export | Old data migrated; Python app retired |
| 5. Insta360 + polish | exiftool helper for INSV, offline-drive state, year stats, signing and notarization | Signed `.app` installed by drag-and-drop |

## 10. Risks and open questions

### Risks

| Risk | Impact | Mitigation |
| --- | --- | --- |
| Rewrite takes longer than planned | The Python app goes stale meanwhile | Ship in phases and keep the Python app running until phase 4. |
| Insta360 GPS needs exiftool (Perl) | Larger bundle, slower INSV reads | Bundle exiftool as a helper and run it in batch mode, only for INSV. |
| CLGeocoder rate limit (~50 requests/min) | Slow place naming on first run | Name places, not files. Cache names and name places in the background. |
| Sandbox blocks external drive access | Rescans fail after relaunch | Security-scoped bookmarks per folder. |
| Unknown camera formats | Files silently skipped | Report skipped files by type after each scan. |

### Open questions

- [ ] Read from the Photos library (PhotoKit) in v1, or folders only?
- [ ] Mac App Store or direct download only?
- [ ] Is a 10 km radius right, or should it adapt (city vs trek)?
- [ ] Keep the Python app as a fallback after v1 ships?
- [ ] Verify INSP GPS via ImageIO on real files.
