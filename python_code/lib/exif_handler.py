"""EXIF data extraction and processing."""

from datetime import datetime
import math
import re
from PIL import Image
from PIL.ExifTags import TAGS, GPSTAGS

# Try to register HEIF support
try:
    from pillow_heif import register_heif_opener
    register_heif_opener()
except ImportError:
    pass  # HEIC/HEIF support not available


def get_exif_data(image_path):
    """Extract EXIF data from an image.
    
    Args:
        image_path: Path object or string path to image file
        
    Returns:
        EXIF data dictionary or None
    """
    try:
        # Convert Path objects to string
        image_path_str = str(image_path)
        with Image.open(image_path_str) as image:
            exif_data = image.getexif()
            if exif_data and len(exif_data) > 0:
                # TIFF-based files (DNG/RAW) read sub-IFDs lazily from the open
                # file, so load GPS + Exif IFDs before the file is closed.
                for ifd in (0x8825, 0x8769):
                    try:
                        exif_data.get_ifd(ifd)
                    except Exception:
                        pass
                return exif_data
            getter = getattr(image, '_getexif', None)
            return getter() if getter else None
    except Exception:
        return None


def get_gps_info(exif_data):
    """Extract GPS information from EXIF data."""
    if not exif_data:
        return None
    
    gps_info = {}
    
    # Check if this is a new-style Exif object with get_ifd method
    try:
        if hasattr(exif_data, 'get_ifd'):
            # New PIL/Pillow style - GPS data is in IFD tag 34853
            gps_ifd = exif_data.get_ifd(34853)
            if gps_ifd:
                for tag, value in gps_ifd.items():
                    decoded = GPSTAGS.get(tag, tag)
                    gps_info[decoded] = value
                return gps_info if gps_info else None
    except (KeyError, AttributeError):
        pass
    
    # Fall back to old method
    for tag, value in exif_data.items():
        decoded = TAGS.get(tag, tag)
        if decoded == "GPSInfo":
            if isinstance(value, dict):
                for gps_tag, gps_value in value.items():
                    gps_decoded = GPSTAGS.get(gps_tag, gps_tag)
                    gps_info[gps_decoded] = gps_value
            return gps_info if gps_info else None
    
    return None


def convert_to_degrees(value):
    """Convert an EXIF (deg, min, sec) rational triple to decimal degrees."""
    try:
        parts = [float(v) for v in value]
    except (TypeError, ValueError, ZeroDivisionError):
        return None
    while len(parts) < 3:
        parts.append(0.0)
    d, m, s = parts[:3]
    result = d + m / 60.0 + s / 3600.0
    return result if math.isfinite(result) else None


def _ref(value, default):
    """Normalize a GPS ref tag (may be str, bytes, or NUL-padded)."""
    if isinstance(value, bytes):
        value = value.decode('ascii', errors='ignore')
    value = str(value or default).strip('\x00 ').upper()
    return value[:1] or default


def get_lat_lon(gps_info):
    """Extract signed (lat, lon) from GPS info, or (None, None) if invalid."""
    if not gps_info:
        return None, None
    from .metadata import valid_coords
    lat = convert_to_degrees(gps_info.get('GPSLatitude'))
    lon = convert_to_degrees(gps_info.get('GPSLongitude'))
    if lat is None or lon is None:
        return None, None
    if _ref(gps_info.get('GPSLatitudeRef'), 'N') == 'S':
        lat = -lat
    if _ref(gps_info.get('GPSLongitudeRef'), 'E') == 'W':
        lon = -lon
    return valid_coords(lat, lon)


EXIF_IFD = 0x8769
_TAG_DATETIME_ORIGINAL = 36867
_TAG_DATETIME_DIGITIZED = 36868
_TAG_DATETIME = 306
_TAG_OFFSET_ORIGINAL = 36881


def _exif_dates(exif_data):
    """Return (DateTimeOriginal, DateTimeDigitized, DateTime, OffsetTimeOriginal).

    DateTimeOriginal/Digitized live in the Exif sub-IFD, not the base IFD, so
    they must be fetched with get_ifd(0x8769) on modern Pillow.
    """
    sub = {}
    if hasattr(exif_data, 'get_ifd'):
        try:
            sub = exif_data.get_ifd(EXIF_IFD) or {}
        except Exception:
            sub = {}
    def pick(tag):
        return sub.get(tag) or exif_data.get(tag)
    return (pick(_TAG_DATETIME_ORIGINAL), pick(_TAG_DATETIME_DIGITIZED),
            exif_data.get(_TAG_DATETIME), pick(_TAG_OFFSET_ORIGINAL))


def get_date_from_exif(exif_data):
    """Return the capture time: DateTimeOriginal > DateTimeDigitized > DateTime."""
    if not exif_data:
        return None
    from .metadata import parse_datetime
    for value in _exif_dates(exif_data)[:3]:
        dt = parse_datetime(value)
        if dt:
            return dt
    return None


def get_date_from_filename(filename):
    """Try to extract date from filename patterns."""
    from .metadata import date_from_filename
    return date_from_filename(filename)


def read_photo_tags(image_path):
    """Read a photo with Pillow and return exiftool-style tags for build_record."""
    exif = get_exif_data(image_path)
    if not exif:
        return {}
    tags = {}
    lat, lon = get_lat_lon(get_gps_info(exif))
    if lat is not None:
        tags['Composite:GPSLatitude'] = lat
        tags['Composite:GPSLongitude'] = lon
    original, digitized, modified, offset = _exif_dates(exif)
    if original:
        tags['EXIF:DateTimeOriginal'] = str(original)
    if digitized:
        tags['EXIF:CreateDate'] = str(digitized)
    if modified:
        tags['EXIF:ModifyDate'] = str(modified)
    if offset:
        tags['EXIF:OffsetTimeOriginal'] = str(offset)
    return tags


def get_comprehensive_exif(image_path):
    """Extract comprehensive EXIF metadata from an image.
    
    Returns:
        Dictionary with all available EXIF data organized by category
    """
    try:
        image_path_str = str(image_path)
        image = Image.open(image_path_str)
        exif_data = image.getexif()
        
        if not exif_data:
            return None
        
        metadata = {
            'camera': {},
            'settings': {},
            'datetime': {},
            'gps': {},
            'image': {},
            'other': {}
        }
        
        # GPS Info
        gps_info = get_gps_info(exif_data)
        if gps_info:
            lat, lon = get_lat_lon(gps_info)
            if lat and lon:
                metadata['gps']['Latitude'] = f"{lat:.6f}"
                metadata['gps']['Longitude'] = f"{lon:.6f}"
            for key, value in gps_info.items():
                if key not in ['GPSLatitude', 'GPSLongitude', 'GPSLatitudeRef', 'GPSLongitudeRef']:
                    metadata['gps'][key] = str(value)
        
        # Image dimensions
        metadata['image']['Width'] = image.width
        metadata['image']['Height'] = image.height
        metadata['image']['Format'] = image.format
        metadata['image']['Mode'] = image.mode
        
        # Parse EXIF tags
        for tag, value in exif_data.items():
            tag_name = TAGS.get(tag, tag)
            
            # Skip GPSInfo as we handle it separately
            if tag_name == 'GPSInfo':
                continue
            
            try:
                # Convert value to string
                if isinstance(value, bytes):
                    value = value.decode('utf-8', errors='ignore')
                value_str = str(value)
                
                # Categorize tags
                if tag_name in ['Make', 'Model', 'LensMake', 'LensModel', 'SerialNumber']:
                    metadata['camera'][tag_name] = value_str
                elif tag_name in ['FNumber', 'ExposureTime', 'ISOSpeedRatings', 'ISO', 
                                  'FocalLength', 'Flash', 'WhiteBalance', 'MeteringMode',
                                  'ExposureMode', 'ExposureProgram', 'ShutterSpeedValue',
                                  'ApertureValue', 'BrightnessValue', 'ExposureBiasValue',
                                  'MaxApertureValue', 'SubjectDistance', 'LightSource',
                                  'DigitalZoomRatio', 'SceneCaptureType', 'GainControl',
                                  'Contrast', 'Saturation', 'Sharpness']:
                    # Format exposure time
                    if tag_name == 'ExposureTime' and isinstance(value, tuple) and len(value) == 2:
                        metadata['settings'][tag_name] = f"1/{int(value[1]/value[0])}s"
                    # Format F-number
                    elif tag_name == 'FNumber' and isinstance(value, tuple) and len(value) == 2:
                        metadata['settings'][tag_name] = f"f/{value[0]/value[1]:.1f}"
                    # Format focal length
                    elif tag_name == 'FocalLength' and isinstance(value, tuple) and len(value) == 2:
                        metadata['settings'][tag_name] = f"{value[0]/value[1]:.1f}mm"
                    else:
                        metadata['settings'][tag_name] = value_str
                elif tag_name in ['DateTime', 'DateTimeOriginal', 'DateTimeDigitized', 
                                  'SubSecTime', 'SubSecTimeOriginal', 'SubSecTimeDigitized',
                                  'OffsetTime', 'OffsetTimeOriginal', 'OffsetTimeDigitized']:
                    metadata['datetime'][tag_name] = value_str
                elif tag_name in ['XResolution', 'YResolution', 'ResolutionUnit', 
                                  'Orientation', 'ColorSpace', 'ExifImageWidth', 
                                  'ExifImageHeight', 'Compression', 'BitsPerSample',
                                  'PhotometricInterpretation', 'SamplesPerPixel']:
                    metadata['image'][tag_name] = value_str
                else:
                    metadata['other'][tag_name] = value_str
            except:
                continue
        
        # Remove empty categories
        metadata = {k: v for k, v in metadata.items() if v}
        
        return metadata if metadata else None
        
    except Exception as e:
        return None
