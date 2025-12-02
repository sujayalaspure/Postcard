"""EXIF data extraction and processing."""

from datetime import datetime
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
        image = Image.open(image_path_str)
        # Try getexif() first (newer method)
        exif_data = image.getexif()
        if exif_data and len(exif_data) > 0:
            return exif_data
        # Fall back to old method
        exif_data = image._getexif()
        if exif_data:
            return exif_data
        return None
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
    """Convert GPS coordinates to degrees."""
    try:
        d, m, s = value
        return float(d) + (float(m) / 60.0) + (float(s) / 3600.0)
    except (TypeError, ValueError, ZeroDivisionError):
        # Handle rational numbers or tuples
        try:
            if hasattr(value[0], 'numerator'):
                d = float(value[0].numerator) / float(value[0].denominator)
                m = float(value[1].numerator) / float(value[1].denominator)
                s = float(value[2].numerator) / float(value[2].denominator)
                return d + (m / 60.0) + (s / 3600.0)
        except:
            pass
    return None


def get_lat_lon(gps_info):
    """Extract latitude and longitude from GPS info."""
    if not gps_info:
        return None, None
    
    try:
        lat = gps_info.get('GPSLatitude')
        lat_ref = gps_info.get('GPSLatitudeRef')
        lon = gps_info.get('GPSLongitude')
        lon_ref = gps_info.get('GPSLongitudeRef')
        
        if lat and lon and lat_ref and lon_ref:
            lat = convert_to_degrees(lat)
            lon = convert_to_degrees(lon)
            
            if lat and lon:
                if lat_ref != 'N':
                    lat = -lat
                if lon_ref != 'E':
                    lon = -lon
                
                return lat, lon
    except Exception:
        pass
    
    return None, None


def get_date_from_exif(exif_data):
    """Extract date from EXIF data."""
    if not exif_data:
        return None
    
    for tag, value in exif_data.items():
        decoded = TAGS.get(tag, tag)
        if decoded in ['DateTimeOriginal', 'DateTime', 'DateTimeDigitized']:
            try:
                date_obj = datetime.strptime(str(value), '%Y:%m:%d %H:%M:%S')
                return date_obj
            except:
                continue
    
    return None


def get_date_from_filename(filename):
    """Try to extract date from filename patterns."""
    patterns = [
        r'(\d{4})[-_]?(\d{2})[-_]?(\d{2})',  # YYYY-MM-DD or YYYYMMDD
        r'(\d{4})(\d{2})(\d{2})',             # YYYYMMDD
    ]
    
    for pattern in patterns:
        match = re.search(pattern, filename)
        if match:
            try:
                year, month, day = match.groups()
                date_obj = datetime(int(year), int(month), int(day))
                return date_obj
            except:
                continue
    
    return None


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
