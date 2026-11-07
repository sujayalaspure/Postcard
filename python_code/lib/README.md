# Travel Location Extractor Library

A modular Python library for extracting location data from photo and video EXIF/metadata.

## Structure

```
lib/
├── __init__.py         # Package initialization and exports
├── exif_handler.py     # Photo EXIF data extraction and GPS parsing
├── video_handler.py    # Video metadata extraction (requires ffmpeg/exiftool)
├── geocoding.py        # Reverse geocoding and location normalization
├── file_scanner.py     # File system operations for media files
├── metadata.py         # Batched exiftool reader (+ Pillow/ffprobe fallback), DJI SRT, date/GPS validation
├── clustering.py       # Deterministic density-seeded clustering
├── extractor.py        # Main extraction logic and LocationExtractor class
├── cache.py            # Caching system for faster re-processing
└── csv_writer.py       # CSV output writing and summary printing
```

## Features

- **Photo Support**: Extract GPS and timestamps from JPEG, PNG, HEIC, HEIF, DNG, CR2, NEF, ARW, TIFF
- **Video Support**: Extract GPS and timestamps from MP4, MOV, M4V, AVI, MKV, and more (requires ffmpeg/exiftool)
- **Smart Caching**: Cache metadata for faster subsequent processing
- **Location Clustering**: Automatically group nearby locations (configurable radius)

## How extraction works (v2)

1. **Scan** with `os.scandir`, skipping macOS `._*` files, hidden files/folders and duplicates.
2. **Cache**: files whose path/size/mtime match a cached entry with the current `CACHE_VERSION`
   are not re-read. Files *without* GPS are cached too, so they are not re-read on every run.
3. **Read metadata** for the remaining files with `exiftool` in batches (4 parallel processes,
   which suits USB hard drives). Photos use `-fast2`; videos are read in full, because `-fast2` drops video GPS.
4. **Capture time** (always local wall-clock time):
   - photos: `DateTimeOriginal` > `CreateDate` > filename > `ModifyDate` > file mtime
   - videos: `CreationDate` (has a tz offset) > DJI `.SRT` > filename with time > `CreateDate` (UTC, converted to local) > mtime
5. **GPS**: `Composite` (signed) > XMP > EXIF + ref. Rejects NaN, out-of-range values and (0, 0).
   DJI drone videos get GPS from their `.SRT` sidecar.
6. **Inference**: media with no GPS but a reliable timestamp take the location of the closest-in-time
   geotagged item within 30 min, but only if the items before and after it agree (so it isn't mid-drive).
   Set `infer_gps_minutes=0` to disable.
7. **Clustering** (`clustering.py`): order-independent, so the same input always gives the same
   clusters. Ids look like `cluster_14.09_74.49` and stay stable between runs.

Options: `LocationExtractor(cluster_radius_km=10, infer_gps_minutes=30, workers=4, use_cache=True)`.

## Modules

### `exif_handler.py`
Handles EXIF data extraction from photos including GPS coordinates and timestamps.

**Functions:**
- `get_exif_data(image_path)` - Extract EXIF data from an image
- `get_gps_info(exif_data)` - Extract GPS information from EXIF data
- `convert_to_degrees(value)` - Convert GPS coordinates to degrees
- `get_lat_lon(gps_info)` - Extract latitude and longitude from GPS info
- `get_date_from_exif(exif_data)` - Extract date from EXIF data
- `get_date_from_filename(filename)` - Try to extract date from filename patterns

### `video_handler.py`
Handles metadata extraction from video files using ffprobe and exiftool.

**Functions:**
- `is_video_file(file_path)` - Check if file is a video
- `get_video_metadata(video_path)` - Extract metadata from video
- `get_video_gps(video_path)` - Extract GPS coordinates from video
- `get_video_date(video_path)` - Extract creation date from video
- `extract_video_metadata_ffprobe(video_path)` - Use ffprobe for extraction
- `extract_video_metadata_exiftool(video_path)` - Use exiftool for extraction

**Requirements:**
- `ffmpeg` (includes ffprobe) - Primary method, fast
- `exiftool` (optional) - Fallback method, more comprehensive

### `geocoding.py`
Performs reverse geocoding to convert coordinates to location names.

**Functions:**
- `get_location_from_coordinates(lat, lon, geolocator)` - Get city name from coordinates
- `normalize_location(location)` - Normalize location names to merge similar locations
- `is_major_city(address_data)` - Check if location is a major city

### `file_scanner.py`
Scans directories for supported media files.

**Functions:**
- `collect_media_files(folder_paths)` - Collect all media files from given paths
- `validate_paths(folder_paths)` - Validate and clean folder paths

**Constants:**
- `SUPPORTED_EXTENSIONS` - Set of supported image and video file extensions

### `extractor.py`
Main extraction logic with caching and location refinement.

**Classes:**
- `LocationExtractor` - Main class for extracting location data from media files

**Methods:**
- `__init__(geolocator, progress_callback=None)` - Initialize the extractor
- `process_files(folder_paths)` - Process all media files and extract location data
- `_process_single_file(file_path)` - Process a single file (internal)
- `_get_cached_location(lat, lon)` - Get location using cache (internal)
- `_refine_locations(location_data)` - Refine locations based on photo density (internal)

### `csv_writer.py`
Writes location data to CSV files and prints summaries.

**Functions:**
- `write_location_csv(location_data, output_file='travel_locations.csv')` - Write location data to CSV
- `print_summary(location_data)` - Print summary of extracted location data

## Usage

### Basic Usage

```python
from geopy.geocoders import Nominatim
from lib.extractor import LocationExtractor
from lib.csv_writer import write_location_csv, print_summary

# Initialize geolocator
geolocator = Nominatim(user_agent="my-app")

# Create extractor
extractor = LocationExtractor(geolocator)

# Process files
folder_paths = ["/path/to/photos"]
location_data = extractor.process_files(folder_paths)

# Print summary
print_summary(location_data)

# Write to CSV
write_location_csv(location_data, "output.csv")
```

### With Progress Callback

```python
def progress_callback(scanned, total):
    print(f"Progress: {scanned}/{total} files")

extractor = LocationExtractor(geolocator, progress_callback=progress_callback)
location_data = extractor.process_files(folder_paths)
```

## Data Structure

The `location_data` returned by `process_files()` is a nested dictionary:

```python
{
    'Month Year': {
        'Location Name': {
            'folders': set(['folder1', 'folder2']),
            'coords': [(lat1, lon1), (lat2, lon2), ...],
            'photos': ['path1', 'path2', ...]
        }
    }
}
```

## Features

- **HEIC/HEIF Support**: Handles both standard and HEIC/HEIF image formats
- **Intelligent Caching**: File-based cache dramatically speeds up subsequent runs
  - Caches EXIF data per file (based on path, size, mtime)
  - Caches geocoding results (~1km precision)
  - Automatic cache invalidation when files change
  - Typical speedup: 10-50x faster on cached files
- **Geocoding Cache**: Caches reverse geocoding results to minimize API calls (~50km regions)
- **Location Refinement**: Analyzes photo density to improve location accuracy
- **Progress Tracking**: Optional callback for real-time progress updates
- **Major City Detection**: Identifies and marks major cities with emoji indicators
- **Batch Processing**: Handles multiple folder paths in a single call
- **Date Extraction**: Extracts dates from EXIF, filename patterns, or file modification time

## Dependencies

- **PIL/Pillow**: Image processing and EXIF extraction
- **pillow-heif**: HEIC/HEIF format support
- **geopy**: Reverse geocoding via Nominatim
- **Python 3.8+**: Required for pathlib and type hints

## Performance

- **First Run**: Processes all files, extracts EXIF, geocodes locations
- **Subsequent Runs**: 10-50x faster using cached data
- Progress updates every 10 files
- Geocoding cached to ~1km precision for persistent storage
- Location refinement triggers for regions with multiple photo clusters
- Cache automatically invalidates when files are modified

### Cache Management

```bash
# View cache statistics
python cli/manage_cache.py stats

# Clear all cache
python cli/manage_cache.py clear

# Clean entries older than 30 days
python cli/manage_cache.py clean --days 30
```

### Disabling Cache

```python
# Disable caching for testing
extractor = LocationExtractor(geolocator, use_cache=False)
```
