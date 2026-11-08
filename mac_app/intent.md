# Intent: Travel Location Extractor for macOS

- **Date:** 2026-11-07
- **Source:** [documentation/PRD.md](../documentation/PRD.md)
- **Plan:** [plan.md](plan.md)

## What we are building

A native macOS app, **Travel Location Extractor**, that turns a year of trip photos and videos
into a browsable travel map. It reads GPS and local capture time from every file in your trip
folders, groups them into places by month, and shows them on a map with a gallery, filters and
routes.

It replaces the Python/Flask app in `python_code/`. Nothing about the user's workflow should get
harder: add folders, scan, browse.

## Why

The Python app works, but it is the wrong shape for how it is used:

- It needs a virtualenv, Homebrew tools and a browser tab, and runs as a local web server.
- Even after the fixes in `python_code/`, it can't read Insta360 files (`.insv`, `.insp`), about 800
  files in the library.
- The UI is an HTML page generated from strings inside `web_app.py`, which is hard to change.
- All data lives in one JSON file that is rewritten on every save.

A native app can use Apple's own media frameworks (ImageIO, AVFoundation), which read most
formats faster than spawning exiftool. It can run work across all cores and keep data in SQLite.

## Who it is for

One person (Sujay), on their own Macs. Trips are shot on an iPhone, a DJI drone and an Insta360,
and stored in dated folders on external USB drives (`/Volumes/Elements`, `/Volumes/Seagate_hdd`).

## Decisions made

| Topic | Decision |
| --- | --- |
| App name | **Travel Location Extractor** |
| Location | `mac_app/` at the repository root |
| Distribution | Personal use. Signed with the existing Apple Development certificate (team `XRLF3Z28PJ`). Notarization is a later, optional step that needs a Developer ID certificate. |
| Sources | Folders on disk and external drives only. No Photos library (PhotoKit) in v1. |
| Sandbox | Off. With personal distribution, the sandbox adds friction (bookmarks, helper tools) without benefit. Folder bookmarks are still stored so offline drives are recognised. |
| UI stack | SwiftUI, MapKit, AVKit, Quick Look |
| Storage | Plain SQLite with a documented schema (GRDB), in Application Support. This differs from the PRD's SwiftData so that scripts and AI agents can read the data safely. |
| AI agents | A built-in read-only MCP server (`tle mcp`, bundled in the app) exposes places, media, timelines and summaries. Write tools (renaming places) are opt-in. |
| Minimum macOS | 14 (Sonoma), as in the PRD |
| Insta360 | Bundle the exiftool Perl script and run it with the system Perl in `-stay_open` batch mode, only for `.insv`/`.insp` files that ImageIO can't read |
| Python app | Kept working in `python_code/` until the Mac app reaches parity (phase 4), then retired |

## What "done" looks like for v1

- Drag the `.app` into Applications and open it, with no venv, Homebrew or browser.
- Add the trip folders once. The app remembers them across launches, including when a drive is
  unplugged.
- A first scan of the full library (about 14k files) takes under 10 minutes from a USB hard drive.
  An unchanged rescan takes under 15 seconds.
- Every file that exiftool can geotag is geotagged, on the correct local day.
- Map, gallery, year/month filters, routes, place names, Open in Finder and import/export all work.
- Existing data from `python_code/data/travel_data.json`, including place names, imports cleanly.
- An AI agent (Claude Desktop or Claude Code) can answer questions like "where was I in March 2026?"
  through the bundled MCP server, with no setup beyond pasting one config snippet.

## Out of scope for v1

Windows/Linux/iOS, editing photos or writing metadata, cloud sync or sharing, face or object
recognition, and the Photos library.
