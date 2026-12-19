# Postcard macOS app

![Postcard for macOS](documentation/Postcard/hero.svg)

Postcard is a native macOS app that turns a travel photo and video library into an explorable
map, and lets you find any moment by describing it. It reads locations and capture dates, groups
media into places and trips, and keeps the library in a local SQLite database.

The app is built in SwiftUI for macOS 14 and later. The main window is titled **Postcard**, while
the underlying project and product identity are **Travel Location Extractor**.

## Map

- Native MapKit map (`MKMapView`) showing every geotagged photo and video, clustered by place.
- Place pages with a gallery, dates, and the trips each place belongs to.
- Trips drawn as routes you can play back, with journals and cover photos.
- Import routes and location history from GPX files and Google Timeline exports.
- Optional reverse geocoding for place names; it can be turned off.

## Smart search

One search box with hybrid ranking across metadata and on-device AI:

- **Places, trips, dates, folders:** "Lisbon 2023", "summer trips", a folder name.
- **Visual search:** describe what is in the frame, for example "sunset on the beach".
- **Audio search:** find videos by what is heard or said, for example "waves" or "birthday song".
- Local model manager downloads and runs the optional models; indexing is resumable and
  runs in the background.

## More features

- Add local folders or external drives and rescan them incrementally.
- Browse by map, place gallery, or year and month.
- Reveal source files in Finder and preview media with Quick Look or inline playback.
- Generate and export a year recap as PNG or PDF.
- Import and export library data, including legacy `travel_data.json` imports.
- Use an on-device MCP server for local AI-agent queries.

All media analysis and indexing run on the Mac. Reverse geocoding is optional and can be disabled.
The app does not upload media or rewrite location metadata in source files.

## Requirements

- macOS 14 (Sonoma) or later
- Apple silicon or Intel Mac
- Swift toolchain 6.0 or later
- Xcode 16 or newer is recommended for the SwiftUI development experience

The first build resolves Swift package dependencies from the internet. The app is not
sandboxed and can access folders with security-scoped bookmarks across drives and launches.

## Run in Xcode

Open [App/Package.swift](App/Package.swift) in Xcode, select the
`TravelLocationExtractor` executable scheme, and run it.

Folder access and media scanning can be tested by dragging folders into the app or using
**Add Folder…** from the File menu.

## Build and install

From this directory, run:

```bash
Scripts/build_app.sh
```

This creates `build/Postcard.app`, copies it to `/Applications/Postcard.app`, and signs it:

- with the first available Apple Development identity, or
- ad hoc when no Apple Development identity is found.

To override the signing identity:

```bash
SIGN_IDENTITY="Your Apple Development certificate" Scripts/build_app.sh
```

For a debug build:

```bash
Scripts/build_app.sh --debug
```

Launch the app with:

```bash
open /Applications/Postcard.app
```

## Project layout

- [App/Sources/AppCore](App/Sources/AppCore) - app state, settings, search, indexing, and shared helpers
- [App/Sources/LibraryFeature](App/Sources/LibraryFeature) - library folders and settings
- [App/Sources/MapFeature](App/Sources/MapFeature) - map, filters, routes, trips, and year stats
- [App/Sources/GalleryFeature](App/Sources/GalleryFeature) - place detail and media thumbnails
- [App/Sources/MomentsFeature](App/Sources/MomentsFeature) - natural-language moment search
- [App/Sources/PostcardFeature](App/Sources/PostcardFeature) - Postcard library grid and detail UI
- [App/Sources/RecapFeature](App/Sources/RecapFeature) - recap data, map, poster, and export
- [TLECore](TLECore) - metadata extraction, SQLite storage, search, CLI, and MCP code
- [Scripts](Scripts) - app packaging and model/reference utilities
- [Models](Models) - optional on-device MobileCLIP model files

## Library and generated data

The library database is stored at:

```text
~/Library/Application Support/Postcard/library.sqlite
```

Optional downloaded or generated models may be stored under:

```text
~/Library/Application Support/Postcard/Models
```

The app cache is separate from the source media. It records file paths, metadata, places, trips,
and non-destructive edits; it does not move or modify the original photos and videos.

## Tests

Run the app package tests:

```bash
cd App
swift test
```

Run the core extraction and storage tests:

```bash
cd TLECore
swift test
```

Or use the repository-level core commands:

```bash
make test
make cli
make reference
```

`make cli` builds the release `tle` executable at
`TLECore/.build/release/tle`.

## Optional visual search models

Visual search is optional. Without the models, map, gallery, trip, and text-search features still
work, but search inside photos and videos is unavailable.

Download the supported MobileCLIP models by following [Models/README.md](Models/README.md).
The packaging script bundles the models into `Postcard.app/Contents/Resources/Models` when they
are present.

## CLI and AI-agent integration

The app package includes `tle`, which also ships inside the built app:

```text
Postcard.app/Contents/MacOS/tle
```

Useful commands include:

```bash
tle scan
tle index
tle search "beach"
tle mcp
```

Run `tle --help` for the complete command and option list. The MCP server communicates over
stdio, opens no network port, and exposes read-only library queries by default. Place renaming
write tools require an explicit opt-in in the app's AI Agents settings.
