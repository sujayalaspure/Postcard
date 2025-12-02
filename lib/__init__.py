"""Library modules for Year Recap travel location extraction."""

__version__ = "1.0.0"

# Import main components for easy access
from .extractor import LocationExtractor
from .csv_writer import write_location_csv, print_summary
from .file_scanner import collect_media_files, validate_paths, SUPPORTED_EXTENSIONS
from .cache import ExtractionCache
from .exif_handler import (
    get_exif_data, get_gps_info, convert_to_degrees,
    get_lat_lon, get_date_from_exif, get_date_from_filename
)
from .geocoding import (
    get_location_from_coordinates, normalize_location, is_major_city
)

__all__ = [
    'LocationExtractor',
    'ExtractionCache',
    'write_location_csv',
    'print_summary',
    'collect_media_files',
    'validate_paths',
    'SUPPORTED_EXTENSIONS',
    'get_exif_data',
    'get_gps_info',
    'convert_to_degrees',
    'get_lat_lon',
    'get_date_from_exif',
    'get_date_from_filename',
    'get_location_from_coordinates',
    'normalize_location',
    'is_major_city',
]
