# Postcard V2 Implementation Plan

- **Date:** 2026-12-16
- **Spec:** [V2_SPEC.md](V2_SPEC.md)
- **Codebase Root:** [mac_app](../../mac_app)
- **Build & Test:** `cd mac_app && make test` for `TLECore`, `cd mac_app/App && swift build` or `Scripts/build_app.sh` for the app bundle

---

## 1. Architecture and Module Layout

V2 builds alongside V1 rather than replacing V1 views in place. Both UIs share `TLECore` and `AppCore` while keeping V1 screens untouched so the **V1 / V2** switcher in Settings works without regressions.

### `mac_app/TLECore` changes
- `TLEModels`: Add value types for V2 media details, tag groups, camera clock offsets, GPX/Timeline tracks, hybrid search hits, and paged grid rows.
- `TLEMetadata`: Apply per-camera `offset_seconds` during scan or re-inference; extract `cameraModel` and `durationSec` cleanly during `PhotoReader` and `VideoReader` passes.
- `TLEExtraction`: Accept adjusted capture timestamps and manual `location_overridden` flags so `GPSInference` and `PlaceBuilder` never clobber user `Move` or `Clear` edits.
- `TLEStore`: Add schema migration v4 for V2 columns, tables, and `FTS5`, plus paged grid queries, year-offset queries, tag/override writes, and `FTS5` sync helpers.
- `TLEVision`: Add `VNRecognizeTextRequest` OCR to `SceneTagger.swift`, support `MobileCLIP2-S2` in `ClipModel.swift`, and add audio classification, `WhisperKit`, and `MLXVLM` story generation in a dedicated `TLEMediaAI` or `TLEVision` module.
- `TLELibrary`: Extend `VisualIndexer` into a resumable multi-stage media indexer with strict post-pass model unloading, plus GPX and Google Timeline parser/importer.
- `TLEMCP`: Untouched for V1 compatibility.

### `mac_app/App` changes
- `AppCore`: Add `uiVersion` to `AppSettings.swift`; expose V2 paged queries, hybrid search, tag/location overrides, camera offset settings, and indexing stage controls on `AppModel`.
- `LibraryFeature`: Add the **App Interface: V1 / V2** toggle to `GeneralTab` in `SettingsView.swift`, plus V2 model download/status controls.
- `PostcardFeature` as a new SwiftPM target:
  - `PostcardRootView` and top bar navigation shell
  - `LibraryHomeView` with AppKit `PostcardCollectionView` (`NSCollectionView`), year jump rail, `PlaceFilter` popover, and Quick Look panel bridge
  - `ClipDetailView` with inline `AVPlayer`, matched-moment scrubber ticks, three related strips, location mini-map, and inspector
  - `PostcardMapView` with AppKit `MKMapView` cluster bridge, synced side drawer, Trips mode, Place Pages, and GPX/Timeline import UI
  - `DrivesIndexingPopover` with per-stage progress and per-camera clock offsets
- `TravelLocationExtractor`: Switch root view in `TravelLocationExtractorApp.swift` based on `model.settings.uiVersion`, while keeping all `AppCommands` menu shortcuts, About, Privacy FAQ, and Reveal Performance Log working in both modes.

---

## 2. External Dependencies and Model Assets

Before Slice 4 begins, wire the following local dependencies and model scripts:

1. **`MobileCLIP2-S2` export script** in `mac_app/Scripts/export_mobileclip2.py`:
   - Uses `open_clip` + `coremltools` to convert `apple/MobileCLIP2-S2` into `mobileclip2_s2_image.mlpackage` and `mobileclip2_s2_text.mlpackage` at 512 dimensions, saved into `mac_app/Models/`.
   - Keep `mac_app/Models` git-ignored as today.
2. **`mlx-swift-lm` SwiftPM dependency** in `TLECore/Package.swift`:
   - Add `https://github.com/ml-explore/mlx-swift-lm` using `MLXVLM` and `MLXLMCommon`.
   - Target `mlx-community/Qwen3-VL-4B-Instruct-4bit` as default and `mlx-community/Qwen3-VL-2B-Instruct-4bit` as optional lightweight fallback, stored in `~/Library/Application Support/Travel Location Extractor/Models/VLM/`.
3. **`WhisperKit` SwiftPM dependency** in `TLECore/Package.swift`:
   - Add `https://github.com/argmaxinc/WhisperKit` for local Core ML transcription using quantized `large-v3-turbo` to support English, Hindi, and Hinglish speech.
   - Store weights in `~/Library/Application Support/Travel Location Extractor/Models/Whisper/`.
4. **Platform deployment check:**
   - Verify whether `mlx-swift-lm` and `WhisperKit` build cleanly under `.macOS(.v14)` in `Package.swift`, or raise minimum platform for the V2 AI target to `.macOS(.v15)` if required by `MLXVLM` Metal kernels while keeping the Mac app running on macOS 27.2.1.

---

## 3. Database Migration Plan in `TLEStore`

Add migration `"v4"` in `mac_app/TLECore/Sources/TLEStore/Schema.swift`, strictly additive over v3:

1. **Extend `media` table:**
   - `camera_model TEXT`
   - `duration_sec REAL`
   - `is_favorite INTEGER NOT NULL DEFAULT 0`
   - `is_hidden INTEGER NOT NULL DEFAULT 0`
   - `manual_lat REAL`
   - `manual_lon REAL`
   - `location_overridden INTEGER NOT NULL DEFAULT 0`
   - `inferred_anchor_id INTEGER REFERENCES media(id) ON DELETE SET NULL`
   - `inferred_delta_sec INTEGER`
   - `story_text TEXT`
   - `story_edited INTEGER NOT NULL DEFAULT 0`
   - `transcript_text TEXT`
   - `ocr_text TEXT`
   - `vlm_model TEXT`
   - `audio_indexed_at TEXT`
2. **Add supporting tables:**
   - `media_tags (media_id INTEGER NOT NULL REFERENCES media(id) ON DELETE CASCADE, group_kind TEXT NOT NULL, label TEXT NOT NULL, is_manual INTEGER NOT NULL DEFAULT 0, is_hidden INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (media_id, group_kind, label))`
   - `camera_offsets (camera_model TEXT PRIMARY KEY, offset_seconds INTEGER NOT NULL DEFAULT 0)`
   - `imported_routes (id INTEGER PRIMARY KEY, name TEXT NOT NULL, source_format TEXT NOT NULL, trip_id TEXT, started_at TEXT, ended_at TEXT, points_json TEXT NOT NULL)`
3. **Add `media_fts` virtual table:**
   - `CREATE VIRTUAL TABLE media_fts USING fts5(media_id UNINDEXED, story_text, transcript_text, ocr_text, tags_text, place_name, folder_path)`
   - Helper in `LibraryStore` rebuilds or updates a single `media_id` row whenever tags, story, transcript, OCR, or place name change.
4. **Covering indexes for V2 runtime speed:**
   - `CREATE INDEX media_v2_timeline ON media(is_hidden, captured_local DESC, id)`
   - `CREATE INDEX media_v2_camera ON media(camera_model)`
   - `CREATE INDEX media_v2_gps_filter ON media(is_hidden, gps_source, location_overridden, captured_local DESC)`

---

## 4. Phased Implementation Slices

### Slice 1: Foundation, Migration, and V1 / V2 Switcher
- **Goal:** Flip cleanly between V1 and V2 in Settings with zero data loss or V1 regression.
- **Tasks:**
  1. Add `v4` migration in `Schema.swift` and update `SCHEMA.md` + `TLEStoreTests`.
  2. Add `UIVersion` enum `.v1 | .v2` to `AppSettings.swift` with tolerant Codable fallback to `.v1`.
  3. Add **App Interface: V1 / V2** picker at the top of `GeneralTab` in `SettingsView.swift`.
  4. Create `PostcardFeature` library target in `App/Package.swift` with `PostcardRootView` and top navigation bar shell.
  5. Update `TravelLocationExtractorApp.swift` to swap between `ContentView()` and `PostcardRootView()` while keeping `AppCommands`, About, Privacy FAQ, Year Stats, Year Recap, and Settings shared.
- **Done criteria:** `make test` passes; toggling V1 <-> V2 in Settings swaps windows immediately without losing selection, filters, or library state.

### Slice 2: Fast Library Grid, Filters, Quick Look, and Year Rail
- **Goal:** Smooth scrolling and instant filtering across tens of thousands of items under 16 ms per frame.
- **Tasks:**
  1. Add paged query APIs in `TLEStore/LibraryQueries.swift`: `fetchMediaPage(filter:sort:limit:offset:)`, `countMedia(filter:)`, and `yearOffsets(filter:)` returning `(year, firstIndex, count)` in one SQL group query.
  2. Build `PostcardCollectionView` wrapping `NSCollectionView` + `NSCollectionViewFlowLayout` via `NSViewRepresentable`:
     - Cell reuse using AppKit views (`NSImageView` + lightweight CALayer badges for duration, orange `?` inferred GPS, and `Offline` state).
     - Thumbnail requests snapped to V1 `ThumbnailLoader` buckets `128, 192, 256, 384, 512` with cancellation on cell reuse.
     - Prefetch window ahead and behind visible `IndexPath`s.
  3. Wire keyboard & mouse behavior:
     - Single click and arrow keys `←`, `→`, `↑`, `↓` update selection inside `NSCollectionView`.
     - `Tab` presents `QLPreviewPanel` as a native Quick Look data source over the current filtered list, updating selection when stepping inside Quick Look.
     - Double-click or `Return` invokes `onOpenDetail(mediaID)`.
  4. Build controls row: `Year / Month` popover reusing `FiltersView` chips bound to `model.filter`, Sort (`Newest first` / `Oldest first` / `Best match`), `Group by day` section headers, `Include hidden`, GPS filter (`All / Real GPS / With inferred`), and thumbnail size slider.
  5. Build right-edge Year Jump Rail that scrolls `NSCollectionView` straight to `firstIndex` on click or vertical drag.
- **Done criteria:** Scrolling 14k+ items, dragging the size slider, and jumping across years stay free of `PerfLog` slow-frame warnings; offline drives show `Offline` placeholders without disk stalls.

### Slice 3: Clip and Photo Detail Workspace
- **Goal:** Rich inspection and non-destructive SQLite editing for any photo or video.
- **Tasks:**
  1. Build `ClipDetailView` in `PostcardFeature` with header breadcrumbs such as `Search · 4 of 38`, Back button, and `←` / `→` keyboard navigation across the active source list.
  2. Build `ClipPlayerStage`:
     - Full photo canvas with zoom/fit, or inline `AVPlayer` for video.
     - Custom scrubber bar displaying matched-moment tick markers from `FrameHit.moments` and user `In` / `Out` range markers.
     - Graceful offline state when the drive is unplugged.
  3. Build the three horizontal related strips beneath the stage:
     - `From this list` using the passed list context
     - `From this folder` via fast SQLite folder-prefix query sorted by `captured_local`
     - `Visually similar` via `FrameSearch` cosine nearest neighbors against the item's frame embedding, comparing `captured_local` date prefix for `Same day` badges
  4. Build the right inspector:
     - File info, Favourite heart, and Hide toggle persisted immediately to `media`
     - Mini-map location card showing solid pin or dashed `#F9B572` circle with `inferred_anchor_id` filename/delta attribution, plus `Move` map picker sheet and `Clear` override button
     - Quick actions: `Copy` file/image, `Reveal in Finder`, `Open Folder`, and `Show on Map`
     - Editable `What's happening` story box, collapsible transcript viewer, `Your keywords` chip editor, and removable auto-tags under `Actions`, `In the picture`, and `Sounds`
- **Done criteria:** Opening a video from a search hit seeks directly to the matched moment; `Move`/`Clear` location, keywords, and story edits persist in SQLite without touching drive files and survive switching to V1 and back.

### Slice 4: Local AI Indexing Pipeline and Hybrid Search
- **Goal:** Full local multi-modal indexing with bounded 18 GB RAM usage and tens-of-milliseconds hybrid search.
- **Tasks:**
  1. **Per-camera clock offsets & GPS anchor tracking:**
     - Record `cameraModel` and `durationSec` in `TLEMetadata`.
     - Update `ExtractionEngine` and `GPSInference` to apply `camera_offsets`, skip `location_overridden = 1` files, and persist `inferred_anchor_id` + `inferred_delta_sec` on inferred rows.
     - Build per-camera offset editor inside `DrivesIndexingPopover`.
  2. **Upgraded visual & OCR pass:**
     - Add `VNRecognizeTextRequest` OCR to `SceneTagger.swift`.
     - Add `Scripts/export_mobileclip2.py` and configure `ClipModel.swift` for `MobileCLIP2-S2` at 512 dimensions, updating `modelID` to `"mobileclip2-s2"` so `visual_index` triggers clean incremental re-indexing.
  3. **Audio & Speech pass:**
     - Extract audio track to temporary PCM via `AVAssetReader` and run `SoundAnalysis` `SNClassifySoundRequest` `.version1` to store top sound tags.
     - Run `WhisperKit` `large-v3-turbo` on clips containing speech segments to store multilingual English, Hindi, and Hinglish transcripts.
  4. **VLM Story pass:**
     - Build a frame-collage generator taking 4 to 9 deduplicated frames per video or 1 resized key image per photo.
     - Run `MLXVLM` `Qwen3-VL-4B-Instruct-4bit` sequentially in a dedicated indexing stage with a structured prompt returning a short action description and action/object tags.
     - Explicitly release the model container and clear MLX GPU buffer cache as soon as the queue finishes or pauses so runtime RAM drops back down.
  5. **Hybrid Search & Model Manager:**
     - Implement `HybridSearchEngine` in `TLECore`: parse date/place hints, run `FTS5` query over `media_fts`, run `FrameSearch` `vDSP_mmul` over `media_frames`, normalize and merge scores into ranked `SearchHit` results with `moments` timestamps.
     - Add Settings UI for downloading, inspecting size, and pausing/resuming `MobileCLIP2-S2`, `Qwen3-VL`, and `WhisperKit`.
- **Done criteria:** End-to-end indexing of sample photos and Hindi/Hinglish/outdoor videos succeeds offline, memory returns to baseline after indexing finishes, and hybrid search combines visual similarity + OCR + VLM story + transcript matches in under 100 ms.

### Slice 5: High-FPS AppKit Map, Trips, Place Pages, and Recap
- **Goal:** Smooth MapKit rendering with full V1 trip, journal, and recap parity.
- **Tasks:**
  1. Build `PostcardMKMapView` wrapping `MKMapView` via `NSViewRepresentable`:
     - Custom `MKAnnotation` subclasses for places/media with `clusteringIdentifier` for native `MKClusterAnnotation` bubble counts.
     - Zoom-tier delegate switching from numbered bubbles to viewport-capped photo markers when zoomed below region threshold.
     - `MKPolyline` overlays for day-colored trip routes, keeping `MKOverlayRenderer` strokes lightweight.
     - Support `Select Zone` drag-box filter and orange `?` dashed-ring styling on inferred locations.
  2. Connect synced right-hand `"N items here"` drawer:
     - Shows exact vs inferred counts, `Group by day`, `Reveal All in Finder`, and reuses `PostcardCollectionView` with `Tab` Quick Look and double-click open to Screen 2.
     - Embed V1 place editing: manual rename, journal note with `SpeechDictation` mic button, and manual/auto cover photo picker.
  3. Port and upgrade Trips mode:
     - Keep V1 `TripsPanel` actions: manual rename, journal note with mic dictation, cover photo, `New Trip`, and `Delete Trip`.
     - Integrate `TripPlayer` for stop-to-stop playback on `MKMapView` with bottom photo strip.
     - Add GPX and Google Timeline JSON parser/importer in `TLELibrary` and store in `imported_routes` for overlay rendering.
     - Add cross-year **Place Pages** grouping every visit to the same spot across years, plus connect V1 `StatsView` and `RecapPosterView`.
- **Done criteria:** Panning and zooming 14k+ points and multi-day routes stays smooth without main-thread hitches; clicking clusters syncs the drawer; GPX import, Trip Playback, Place Pages, and Year Recap export work end to end.

---

## 5. Verification and Performance Guardrails

- **Automated tests (`TLECore`):**
  - `TLEStoreTests`: verify v3 -> v4 additive migration preserves existing places/media, V1 queries still pass after V4 migration, and `FTS5` + paged queries return exact offsets.
  - `TLEExtractionTests`: verify `camera_offsets` adjustment, `location_overridden` preservation, and `inferred_anchor_id` accuracy.
  - `TLEVisionTests`: verify OCR output, `SoundAnalysis` tags, and hybrid score blending.
- **Manual benchmarks on M3 Pro 18 GB:**
  - Confirm V1 and V2 switch cleanly with the same database file.
  - Profile memory before, during, and after `Qwen3-VL-4B-Instruct-4bit` + `WhisperKit` indexing to confirm weights unload cleanly.
  - Inspect `PerfLog` after rapid grid scrolling, year-rail scrubbing, and map panning to verify zero frame drops above 16 ms.
