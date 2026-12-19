# Postcard V2 Progress Summary

**Date:** 2026-12-16  
**Branch:** `master` (HEAD at `bc785f2`)

---

## 1. Documentation & Planning

Created in [Postcard](file:///Users/sujayalaspure/Documents/projects/Year_recap/documentation/Postcard):

- [V2_SPEC.md](file:///Users/sujayalaspure/Documents/projects/Year_recap/documentation/Postcard/V2_SPEC.md) — Full V2 "Postcard" specification covering:
  - V1 / V2 switcher in Settings sharing `TLECore` and SQLite
  - Performance-first rules (16 ms frame budget, SQLite-only edits, no offline file caching, no hover-scrubbing or People clustering in Phase 1, no MCP)
  - 7-color Postcard palette with PNG swatches in [swatches](file:///Users/sujayalaspure/Documents/projects/Year_recap/documentation/Postcard/swatches)
  - 4 screens (Search & Library Home, Clip & Photo Detail, Map & Trips, Drives/Indexing/Settings)
  - Local AI stack (Apple Vision + OCR, `MobileCLIP2-S2`, `Qwen3-VL-4B-Instruct-4bit` via `MLXVLM`, Apple `SoundAnalysis`, `WhisperKit`)
- [V2_IMPLEMENTATION_PLAN.md](file:///Users/sujayalaspure/Documents/projects/Year_recap/documentation/Postcard/V2_IMPLEMENTATION_PLAN.md) — 5-slice architecture, additive `v4` schema plan, and verification checklist.

---

## 2. Implemented & Landed on `master`

### Slice 1 — Database `v4` & App Shell (Verified)
- **`a5817bf` — `v4` Schema & Paged Grid Queries (`TLECore`)**
  - [Schema.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEStore/Schema.swift), [SCHEMA.md](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEStore/SCHEMA.md): Additive `v4` migration extending `media`, adding `media_tags`, `camera_offsets`, `imported_routes`, `media_fts` (FTS5 + delete trigger), and covering indexes.
  - [PostcardGrid.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEModels/PostcardGrid.swift), [LibraryQueries+Grid.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEStore/LibraryQueries+Grid.swift): Paged `fetchMediaPage`, `countMedia`, `yearOffsets`, and `rebuildMediaFTS`.
  - [GridQueryTests.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Tests/TLEStoreTests/GridQueryTests.swift), [StoreTests.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Tests/TLEStoreTests/StoreTests.swift): Migration and query tests.
- **`b3d650e` — V1/V2 Switcher & `PostcardFeature` Shell (`App`)**
  - [AppSettings.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/AppCore/AppSettings.swift), [SettingsView.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/LibraryFeature/SettingsView.swift): `UIVersion` (`.v1` / `.v2`) and General tab switcher.
  - [Package.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Package.swift), [TravelLocationExtractorApp.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/TravelLocationExtractor/TravelLocationExtractorApp.swift): `PostcardFeature` target and root view switch.
  - [PostcardTheme.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/PostcardTheme.swift), [PostcardRootView.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/PostcardRootView.swift), [AppSettingsTests.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Tests/AppCoreTests/AppSettingsTests.swift).

### Slice 2 — Virtualized Library Grid, Quick Look & Year Rail (Verified)
- **`069c91e` — `LibraryHomeView` & `NSCollectionView` Grid (`App`)**
  - [AppModel+PostcardGrid.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/AppCore/AppModel+PostcardGrid.swift): Off-main-actor paged queries with 16 ms `PerfLog` checks.
  - [PostcardCollectionView.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/PostcardCollectionView.swift): Reusable `NSCollectionView` grid, bucketed `ThumbnailLoader` loading, `Group by day` headers, duration / inferred `?` / `Offline` badges, keyboard & mouse navigation.
  - [QuickLookBridge.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/QuickLookBridge.swift): `Tab` Quick Look preview panel over online items.
  - [YearJumpRail.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/YearJumpRail.swift), [LibraryHomeView.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/LibraryHomeView.swift), [ThumbnailLoader.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/GalleryFeature/ThumbnailLoader.swift), [PostcardGridTests.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Tests/AppCoreTests/PostcardGridTests.swift).

### Slice 3 — Clip & Photo Detail Workspace (Verified)
- **`e2cd468` — Detail Models, Queries & SQLite Mutations (`TLECore`)**
  - [PostcardDetail.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEModels/PostcardDetail.swift), [LibraryStore+PostcardDetail.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEStore/LibraryStore+PostcardDetail.swift), [PostcardDetailTests.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Tests/TLEStoreTests/PostcardDetailTests.swift): `PostcardMediaDetail`, `fetchFolderNeighbors`, SQLite-only edits (`setFavorite`, `setHidden`, `setManualLocation`, `clearLocation`, `setStoryText`, `addKeyword`, `removeOrHideTag`), and cleared-location filter fix.
- **`3568563` & `2eeb9d8` — `ClipDetailView` & Stage (`App`)**
  - [AppModel+PostcardDetail.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/AppCore/AppModel+PostcardDetail.swift): Detail loaders, `FrameSearch` visual similarity with `Same day` badge, and `.postcardLibraryDidMutate` notifications.
  - [ClipPlayerStage.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/ClipPlayerStage.swift): Photo zoom/pan canvas + `AVPlayerView` with matched-moment ticks, `In`/`Out` markers, and `Offline` state.
  - [LocationOverrideSheet.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/LocationOverrideSheet.swift), [ClipDetailView.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/ClipDetailView.swift), [PostcardDetailUITests.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Tests/AppCoreTests/PostcardDetailUITests.swift).

### Slice 4A — Metadata, Camera Offsets, OCR, SoundAnalysis, MobileCLIP2-S2 & Hybrid Search (Verified)
- **`ff3ec8a` — Core AI & Search (`TLECore` & `Scripts`)**
  - [CameraModelFormatter.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEMetadata/CameraModelFormatter.swift), [PhotoReader.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEMetadata/PhotoReader.swift), [VideoReader.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEMetadata/VideoReader.swift): Extracted `cameraModel` and `durationSec`.
  - [LibraryStore+CameraOffsets.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEStore/LibraryStore+CameraOffsets.swift), [GPSInference.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEExtraction/GPSInference.swift), [ExtractionEngine.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEExtraction/ExtractionEngine.swift): Per-camera clock offsets, `location_overridden = 1` preservation, `inferred_anchor_id` and `inferred_delta_sec`.
  - [SceneTagger.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEVision/SceneTagger.swift), [SoundTagAnalyzer.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEVision/SoundTagAnalyzer.swift): `VNRecognizeTextRequest` OCR and `SoundAnalysis` ambient sound tags.
  - [ClipModel.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEVision/ClipModel.swift), [export_mobileclip2.py](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/Scripts/export_mobileclip2.py): `MobileCLIP2-S2` support with `s0` fallback.
  - [HybridSearch.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLEModels/HybridSearch.swift), [HybridSearchEngine.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Sources/TLELibrary/HybridSearchEngine.swift), [Slice4ATests.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Tests/TLELibraryTests/Slice4ATests.swift): FTS5 BM25 + `FrameSearch` vector blending.

### Slice 5 — High-FPS Map, Trips, Place Pages & Route Import (Landed, Pending Final Verification)
- **`bc785f2` — Map & Trips Components (`App`)**
  - [RouteImportService.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/AppCore/RouteImportService.swift), [RouteImportTests.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Tests/AppCoreTests/RouteImportTests.swift): GPX and Google Timeline JSON parser + `imported_routes` persistence.
  - [PostcardMKMapView.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/PostcardMKMapView.swift): AppKit `MKMapView` with recycled `MKAnnotationView` / `MKClusterAnnotation`, zoom-tiered photo markers, day-colored `MKPolyline` routes, `#F9B572` inferred styling, `Select Zone`, and `PostcardTripPlayer`.
  - [MapDrawerView.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/MapDrawerView.swift), [PlacePageView.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/PlacePageView.swift), [PostcardTripsView.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/App/Sources/PostcardFeature/PostcardTripsView.swift).

---

## 3. Uncommitted Changes in Working Tree

- [Package.swift](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Package.swift) and [Package.resolved](file:///Users/sujayalaspure/Documents/projects/Year_recap/mac_app/TLECore/Package.resolved): Added `mlx-swift-lm` (`3.33.0`) and `WhisperKit` (`1.0.0+`).

---

## 4. Remaining Work (Paused on Quota / Server Restart)

1. **Slice 4B (`TLECore`)**: `MediaStoryCollage`, `LocalAIModels` (`PostcardModelManager`, `MLXVLM` / `WhisperKit` adapters with post-pass `unload()`), `PostcardIndexingPipeline`, and tests.
2. **Slice 4 & 5 Wiring (`App`)**: Connect `PostcardTripsView` into `PostcardRootView.swift`, connect `HybridSearchEngine` into `LibraryHomeView` / `PostcardCollectionView` (with matched-moment badges), add `DrivesIndexingPopover` (with per-camera clock offsets), and add V2 model controls in `SettingsView.swift`.
3. **Final Verification**: Verify `bc785f2` (`map-trips`), Slice 4B, and the final wiring with `swift test` and `swift build`.
