# Travel Location Extractor

Extracts GPS locations and capture times from your trip photos and videos, groups them
into places by month, and shows them on an interactive map.

## Run it

```bash
./run.sh                 # web app on http://localhost:5001
```

First time only, if there is no virtual environment yet: `./setup.sh`. `run.sh` uses
`location/` or `venv/` in this folder or in the repository root.

Video metadata needs `exiftool` (and optionally `ffmpeg`): `brew install exiftool ffmpeg`.

## Layout

```
python_code/
├── web_app.py          Flask web app (entry point used by run.sh)
├── run.sh / setup.sh   Start the web app / create the virtual environment
├── lib/                Core library: metadata reading, clustering, cache, merge, map builder
│   └── paths.py        Where data, templates and caches live
├── cli/                Command-line tools
│   ├── extract_travel_locations.py   Extract locations to data/travel_locations.csv
│   ├── visualize_map.py              Build data/travel_map.html from that CSV
│   └── manage_cache.py               Show stats for, clean or clear the extraction cache
├── tests/              Manual test scripts (test_video_extraction.py <video>)
├── templates/          Flask templates (regenerated from web_app.py on startup)
├── data/               travel_data.json, travel_map.html, .extraction_cache.json
├── macos/              py2app launcher, setup.py and build_app.sh
└── docs/               macOS app and video support docs
```

`templates/*.html` are rewritten from strings inside `web_app.py` every time the server
starts, so make UI changes in `web_app.py`.

## Command-line tools

Run from this folder:

```bash
python cli/extract_travel_locations.py
python cli/visualize_map.py
python cli/manage_cache.py stats
```
