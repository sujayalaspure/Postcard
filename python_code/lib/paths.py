"""Central file locations, so nothing depends on the current working directory."""

import sys
from pathlib import Path

if getattr(sys, 'frozen', False):
    # py2app bundle: app_launcher.py chdirs into Contents/Resources
    ROOT = Path.cwd()
else:
    ROOT = Path(__file__).resolve().parent.parent  # python_code/

TEMPLATES_DIR = ROOT / 'templates'
STATIC_DIR = ROOT / 'static'
DATA_DIR = ROOT / 'data'

TRAVEL_DATA_FILE = DATA_DIR / 'travel_data.json'        # unified storage used by the web app
EXTRACTION_CACHE_FILE = DATA_DIR / '.extraction_cache.json'
TRAVEL_MAP_FILE = DATA_DIR / 'travel_map.html'
FILTERED_MAP_FILE = DATA_DIR / 'filtered_map.html'
LOCATIONS_CSV_FILE = DATA_DIR / 'travel_locations.csv'  # CLI output

DATA_DIR.mkdir(parents=True, exist_ok=True)
