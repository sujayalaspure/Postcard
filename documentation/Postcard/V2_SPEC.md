# Postcard V2 Spec: UI Revamp, User Flow, and Architecture

- **Date:** 2026-12-16
- **Project:** Travel Location Extractor -> **Postcard V2**
- **Target Hardware:** Apple Silicon Mac, verified against Apple M3 Pro, 18 GB unified memory, macOS 27.2.1
- **References:** [Postcard Notes](Video-finder%20features%20and%20how%20it%20works%20%E2%80%93%20Postcard.html) · [Video-finder Teardown](Video-finder%20features%20and%20how%20it%20works%20%E2%80%93%20Tab%201.html) · [V1 Plan](../../mac_app/plan.md)

---

## 1. Goals and Core Principle

Postcard V2 revamps the Mac app around two user jobs:

1. **Find photos and clips from an older trip.**
2. **Find one remembered moment** from the place and what was happening at the time.

### Thumb rule: Runtime performance comes first

Every V2 screen, query, and map interaction must stay smooth and responsive under the 16 ms frame budget tracked by `PerfLog`.

- **Indexing may be slow; browsing cannot be.** Heavy AI passes run as a resumable one-time or occasional background job. Once complete, all search, filtering, scrolling, and map interactions read precomputed data from SQLite.
- **If a feature hurts runtime speed, redesign or park it.** Video hover-scrubbing and People face clustering are parked for Phase 2 for this reason.
- **No original file edits, no offline file copies.** Original media stays untouched on external drives. Search works anytime from SQLite, while thumbnails and playback load only when drives are connected.

---

## 2. Coexistence with V1

V1 and V2 share `TLECore`, the same SQLite library database, and the same external drive bookmarks.

- **Settings switcher:** Add a `uiVersion` setting in `AppSettings` with a prominent **App Interface: V1 / V2** toggle at the top of the General tab in `SettingsView`.
- **Root view switch:** `TravelLocationExtractorApp.swift` swaps between V1 `ContentView` and the new V2 `PostcardRootView` from a dedicated `PostcardFeature` SwiftPM target in `mac_app/App/`.
- **Additive schema only:** All V2 SQLite additions in `TLEStore/Schema.swift` use additive migrations so switching back to V1 never breaks V1 queries.
- **MCP excluded:** V1's existing `TLEMCP` target remains untouched so V1 stays intact. V2 adds no MCP features and no cloud "Ask Claude" flow. Everything in V2 runs locally on the Mac.

---

## 3. Scope Boundaries

### In V2 Phase 1
- V1 / V2 interface switcher in Settings
- Search and Library Home with virtualized `NSCollectionView` grid, Year/Month multi-select filters, Quick Look preview on `Tab`, and right-edge year jump rail
- Clip and Photo Detail screen with inline `AVPlayer`, matched-moment scrubber markers, three related strips, quick actions, and editable tags/overrides
- High-FPS AppKit `MKMapView` with clustered counts, synced media drawer, inferred-location badges and overrides, Place/Trip notes with voice dictation, manual Place/Trip edits and cover photos, day-colored trip routes, Trip Playback, GPX and Google Timeline import, cross-year Place Pages, and Year Recap
- Library JSON Import/Export, About/Privacy FAQ, and Performance Log shortcuts
- Per-camera clock offset adjustments before GPS inference
- Full local AI indexing pipeline: Apple Vision tags and OCR, `MobileCLIP2-S2`, `Qwen3-VL-4B-Instruct-4bit` via `MLXVLM`, Apple `SoundAnalysis`, and `WhisperKit`

### Parked for V2 Phase 2
- Video thumbnail hover-scrubbing
- People detection and face clustering (finding only the user and their things is built: Settings → You)

### Out of Scope
- MCP integration and cloud LLM calls
- Local disk caching of previews or video scrub sprites for unplugged drives
- Writing tags, favourites, or location fixes back into original files on external drives
- Legacy `travel_data.json` import from the Python app

---

## 4. Brand Identity and Palette

Postcard uses the sunset mountain-road photo print icon and its seven-color palette from the Postcard notes, adapted cleanly to native macOS dark and light appearances.

| Token | Hex | Role in V2 UI |
| --- | --- | --- |
| Night | ![#2B2545](swatches/2B2545.png) `#2B2545` | Deep brand accent, dark header highlights, icon backdrop |
| Off-white | ![#FFF8EC](swatches/FFF8EC.png) `#FFF8EC` | Warm light-mode card surfaces and photo print borders |
| Sunset orange | ![#F9B572](swatches/F9B572.png) `#F9B572` | Primary warm highlight, inferred-location `?` badges, dashed GPS ring |
| Cream | ![#FFF0CC](swatches/FFF0CC.png) `#FFF0CC` | Soft warm badge fills and subtle active selection tints |
| Clay | ![#C9705A](swatches/C9705A.png) `#C9705A` | Secondary route accents, trip markers, alert highlights |
| Rose | ![#A9505A](swatches/A9505A.png) `#A9505A` | Favourite heart accent and warm chart/stat series |
| Plum | ![#5B3A5E](swatches/5B3A5E.png) `#5B3A5E` | Muted pill backgrounds and secondary dark-mode surfaces |

System text, materials, and controls continue to follow macOS appearance rules for contrast and legibility.

---

## 5. V2 User Flow and Screens

V1 opens on a sidebar and map with search in a modal. V2 flips the entry point to a full-bleed search and library workspace with a single compact top bar.

```text
Top Bar: [ < Back ] [ What are you searching for? ]   [ Library | Map | Trips ] [ All | Photos | Videos ] [ Index Status ] [ Settings ]
```

### Screen 1: Search and Library Home
- **Default state:** Chronological grid ordered newest-first across all indexed media, with an optional compact strip of recent trips at the top.
- **Active search:** Natural-language queries like `"gokarna cliff sunset"` or `"hiking in rain"` run hybrid SQL full-text and `MobileCLIP2-S2` vector matching. Matching videos display a matched-moment timestamp badge and jump to that moment when opened.
- **Controls row:**
  - `Year / Month` filter pill opening V1's multi-select Year and Month chip grid backed by `PlaceFilter`
  - Sort selector for `Newest first`, `Oldest first`, and `Best match` when searching
  - `Group by day` toggle when browsing chronologically
  - `Include hidden` toggle, GPS filter for `All / Real GPS / With inferred`, thumbnail size slider, and match count
- **Grid navigation and Quick Look:**
  - Single click or arrow keys `←`, `→`, `↑`, `↓` move selection inside the grid without leaving Screen 1
  - `Tab` on the selected item opens the native macOS Quick Look preview panel so you can skim and step through items directly
  - Double-click or `Return` / `Enter` opens **Screen 2: Clip and Photo Detail**
- **Virtualized grid and year rail:**
  - Backed by AppKit `NSCollectionView` with cell reuse and paged SQLite queries rather than loading the full library into SwiftUI state.
  - Dragging the thumbnail size slider updates cell geometry smoothly while snapping image requests to V1's five pixel buckets `128, 192, 256, 384, 512`.
  - A vertical year rail on the right edge queries item offsets per year once per filter change and jumps directly to that scroll index without decoding skipped rows.
- **Card states:**
  - Online: Thumbnail loaded through V1's `ThumbnailLoader`, video duration badge at bottom-left, subtle orange `?` badge at top-right if location was inferred.
  - Unplugged drive: Clean `Offline` placeholder matching V1 `ThumbnailCell`, while still surfacing search matches, capture date, place name, tags, and VLM story text.

### Screen 2: Clip and Photo Detail
Double-clicking any item or pressing `Return` from Search, Library, or the Map drawer opens the full-window detail workspace. A breadcrumb header tracks the source list, such as `Search · 4 of 38` or `Gokarna · 29 of 81`, with `←` and `→` keyboard stepping.

- **Left main stage:**
  - Large photo canvas or inline `AVPlayer` video player.
  - Player timeline displays tick markers for every matched search moment inside the video, plus `In` and `Out` range markers.
- **Three related strips below the player:**
  1. **From this list:** Items from the active search result or map cluster.
  2. **From this folder:** Neighboring files in the same folder ordered by capture time.
  3. **Visually similar:** Nearest matches from `MobileCLIP2-S2` embeddings, tagged `Same day` when taken on the same date.
- **Right inspector panel:**
  - **File details:** Capture date and local time, folder path, filename, camera model, Favourite heart, and Hide toggle.
  - **Location card:** Mini-map showing a solid pin for real GPS, or a dashed `#F9B572` circle labeled `Inferred location` naming the anchor file and time offset it was borrowed from. Includes `Move` to pick coordinates on a map and `Clear` to remove a bad guess. Both actions save only in SQLite.
  - **Quick actions:** `Copy`, `Reveal in Finder`, `Open Folder`, and `Show on Map`.
  - **Story and transcript:** VLM-generated `What's happening` description, editable by the user, plus collapsible speech transcript when dialogue was detected.
  - **Tags:** `Your keywords` with inline `Add…` input, followed by removable auto-tags grouped into `Actions`, `In the picture`, and `Sounds`.

### Screen 3: Map and Trips
Reuses V1's location extraction, `GPSInference`, `PlaceBuilder`, and `Trips` logic inside a faster AppKit `MKMapView` container.

- **Performance architecture:**
  - Uses `MKMapView` via `NSViewRepresentable` with recycled `MKAnnotationView` and native `MKClusterAnnotation` rather than hundreds of live SwiftUI `Annotation` views.
  - Zoomed out: Numbered cluster bubbles and simplified route polylines.
  - Zoomed in: Switches to place cover or photo markers capped to the visible viewport.
- **Filter bar:** `All / Photos / Videos`, Place search, `Dates` popover with V1's multi-select Year and Month chips synced with `PlaceFilter`, `Include inferred` toggle, Route toggle, and `Select Zone` box filter.
- **Synced side drawer:**
  - Selecting a cluster, place, or zone opens `"N items here"` showing exact vs inferred counts, `Group by day` toggle, `Reveal All in Finder`, and the virtualized thumbnail grid with the same single-click/arrow selection, `Tab` Quick Look preview, and double-click/`Return` open behavior as Screen 1.
  - Place header preserves V1's manual place renaming, journal note with microphone voice dictation via `SpeechDictation`, and manual or auto cover photo controls.
- **Trips and Place Pages:**
  - Full V1 trip management: manual trip renaming, journal notes with voice dictation, cover photo selection, `New Trip` creation, and `Delete Trip`.
  - Day-colored routes joining stops in time order.
  - Upgraded `TripPlayer` for stop-to-stop playback with photo strip.
  - GPX and Google Timeline route import.
  - Cross-year Place Pages aggregating every visit to a location across years, plus V1 Year Stats and Year Recap poster export.

### Screen 4: Drives, Indexing, Settings, and Utilities
- **Drives and Indexing popover:**
  - Lists all added library folders with connected or offline status.
  - Progress bars split across Extraction/GPS, Vision/Embeddings, Audio/Whisper, and VLM Story passes, with Pause, Resume, and Cancel controls.
  - **Per-camera clock offsets:** Lists detected camera models and lets you assign a signed time offset per camera, such as `-05:30` or `+00:14`, so camera clock drift can be fixed before `GPSInference` and route ordering run.
- **Settings and Library utilities:**
  - **General:** Top-level **App Interface: V1 / V2** switcher, geocoding and refresh automatic place names, route visibility, and auto place covers refresh.
  - **Models & Storage:** Installed status, disk footprint, and one-click download/re-index controls for `MobileCLIP2-S2`, `Qwen3-VL-4B-Instruct-4bit` with optional `2B` fallback, and `WhisperKit`.
  - **Library & Menu Commands:** Preserves V1 Library JSON Import and Export, About, Privacy & Safety FAQ, and Reveal Performance Log.

---

## 6. Local AI and Indexing Pipeline

All models run locally on Apple Silicon with zero cloud calls. Heavy models load only during background indexing and unload immediately afterward so runtime RAM stays minimal on an 18 GB M3 Pro.

| Stage | Engine / Model | Source / Packaging | Output Stored in SQLite |
| --- | --- | --- | --- |
| 1. Metadata & Location | `TLEMetadata` + `GPSInference` + `PlaceBuilder` | Built-in Swift + bundled `exiftool` | Capture time with camera offset, GPS, inferred flag + anchor link, place cluster |
| 2. Frame Sampling | `FrameSampler` + cosine dedup | Built-in `AVFoundation` + `ImageIO` | Deduplicated keyframes for videos; full photos |
| 3. Vision & OCR | Apple `Vision`: `VNClassifyImageRequest`, `VNDetectHumanRectanglesRequest`, `VNRecognizeTextRequest` | Built into macOS Neural Engine | Scene labels, people count, OCR text from signs/storefronts |
| 4. Embeddings | `MobileCLIP2-S2` at 512 dims | Core ML `.mlpackage` exported via `coremltools`, cached outside git | Float16-packed 512-d frame vectors in `media_frames` |
| 5. VLM Story | `mlx-community/Qwen3-VL-4B-Instruct-4bit` | Downloaded on first index via `mlx-swift-lm` `MLXVLM` | Plain-English description of actions and setting per item |
| 6. Sound & Speech | Apple `SoundAnalysis` `SNClassifySoundRequest` + `WhisperKit` `large-v3-turbo` quantized | `SoundAnalysis` built-in; `WhisperKit` Core ML downloaded once | Ambient sound tags + multilingual English, Hindi, and Hinglish transcript |

### Hybrid Search Ranking
When the user types a query in Search:
1. Structured tokens such as dates, years, or known place names narrow candidate media IDs in SQLite.
2. SQLite `FTS5` searches VLM story text, transcripts, Vision tags, OCR text, user keywords, place names, and folder names.
3. In parallel, `FrameSearch` runs `vDSP_mmul` dot products over float16-packed `MobileCLIP2-S2` vectors, returning top matching media IDs and exact `timeSec` moments.
4. Scores are normalized and blended so exact text matches and visual matches reinforce each other, updating results within tens of milliseconds.

---

## 7. Additive Database Schema Plan

To keep V1 working smoothly when toggled in Settings, V2 adds tables and nullable/defaulted columns through a new migration in `TLECore/Sources/TLEStore/Schema.swift` without altering V1's existing column meanings.

- **`media` additions:** `camera_model TEXT`, `duration_sec REAL`, `is_favorite INTEGER NOT NULL DEFAULT 0`, `is_hidden INTEGER NOT NULL DEFAULT 0`, `manual_lat REAL`, `manual_lon REAL`, `location_overridden INTEGER NOT NULL DEFAULT 0`, `inferred_anchor_id INTEGER`, `inferred_delta_sec INTEGER`, `story_text TEXT`, `story_edited INTEGER NOT NULL DEFAULT 0`, `transcript_text TEXT`, `ocr_text TEXT`, `vlm_model TEXT`, `audio_indexed_at TEXT`.
- **`media_tags` table:** `media_id`, `group_kind` for `keyword | action | picture | sound`, `label`, `is_manual`, `is_hidden` so users can add keywords or dismiss wrong auto-tags without modifying originals.
- **`camera_offsets` table:** `camera_model TEXT PRIMARY KEY`, `offset_seconds INTEGER NOT NULL DEFAULT 0`.
- **`media_fts` virtual table:** `FTS5` index synced over `story_text`, `transcript_text`, `ocr_text`, `tags`, `place_name`, and `folder_path`.
- **`imported_routes` table:** Stores imported GPX and Google Timeline tracks linked by date range or trip ID.

---

## 8. Phased Implementation Plan

Build in five testable slices behind the Settings V1 / V2 toggle, verifying `PerfLog` frame budgets and `TLECore` tests at each step.

1. **Slice 1: Foundation & Switcher**
   - Add additive GRDB migration in `TLEStore`.
   - Add `uiVersion` to `AppSettings` and the **V1 / V2** switcher in `SettingsView`.
   - Create `PostcardFeature` target and root shell in `TravelLocationExtractorApp`.
2. **Slice 2: Fast Library & Search Grid**
   - Build paged SQLite queries + year-index query in `TLEStore`.
   - Build `NSCollectionView` virtualized grid, bucketed `ThumbnailLoader` integration, Offline states, Year/Month filter popover, sort and `Group by day` controls, right-edge year rail, and keyboard selection with `Tab` Quick Look preview.
3. **Slice 3: Clip & Photo Detail Workspace**
   - Build detail layout with inline `AVPlayer`, matched-moment ticks, `In`/`Out` markers, and the three related horizontal strips.
   - Wire right inspector for metadata, Favourite/Hide, `Move`/`Clear` location overrides, quick actions, and editable tags.
4. **Slice 4: Local AI Indexing & Hybrid Search**
   - Add `VNRecognizeTextRequest` OCR, `SoundAnalysis`, `WhisperKit` Hindi/Hinglish transcription, `MobileCLIP2-S2` export/loading, and `MLXVLM` `Qwen3-VL-4B-Instruct-4bit` story generation with strict post-pass memory unloading.
   - Add per-camera clock offsets and `FTS5` + `FrameSearch` blended ranking.
5. **Slice 5: High-FPS Map & Trips**
   - Build `MKMapView` AppKit bridge with `MKAnnotationView` and `MKClusterAnnotation` reuse and viewport-capped photo markers.
   - Connect synced right-hand media drawer, day-colored trip routes, Trip Playback, GPX/Timeline import, Place Pages, and Year Recap.
