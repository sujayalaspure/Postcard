"""Video metadata extraction using subprocess and exiftool fallback."""

import subprocess
import json
import re
from datetime import datetime
from pathlib import Path


def convert_dms_to_decimal(dms_str):
    """Convert GPS coordinates from DMS (Degrees Minutes Seconds) to decimal.
    
    Args:
        dms_str: String like "28 deg 35' 59.28\" N" or "94 deg 8' 5.64\" E"
        
    Returns:
        Float decimal degrees
    """
    try:
        # Remove extra spaces and normalize
        dms_str = dms_str.strip()
        
        # Check for direction (N/S/E/W)
        direction = 1
        if dms_str.endswith(('S', 'W')):
            direction = -1
        dms_str = dms_str.rstrip('NSEW ').strip()
        
        # Parse degrees, minutes, seconds
        # Handle formats like "28 deg 35' 59.28\"" or "28°35'59.28\""
        parts = re.split(r'[°\s]+deg[rees]*[\s]+|[\'′]|[\"″]', dms_str)
        parts = [p.strip() for p in parts if p.strip()]
        
        if len(parts) >= 1:
            degrees = float(parts[0])
            minutes = float(parts[1]) if len(parts) > 1 else 0
            seconds = float(parts[2]) if len(parts) > 2 else 0
            
            decimal = degrees + (minutes / 60.0) + (seconds / 3600.0)
            return decimal * direction
    except Exception:
        pass
    
    return None


def is_video_file(file_path):
    """Check if file is a video based on extension."""
    video_extensions = {'.mp4', '.mov', '.m4v', '.avi', '.mkv', '.wmv', '.flv', '.webm', '.3gp', '.mts'}
    return Path(file_path).suffix.lower() in video_extensions


def extract_video_metadata_ffprobe(video_path):
    """Extract metadata from video using ffprobe (part of ffmpeg).
    
    Args:
        video_path: Path to video file
        
    Returns:
        dict with 'date', 'latitude', 'longitude' or None
    """
    try:
        # Try ffprobe first
        cmd = [
            'ffprobe',
            '-v', 'quiet',
            '-print_format', 'json',
            '-show_format',
            '-show_streams',
            str(video_path)
        ]
        
        result = subprocess.run(cmd, capture_output=True, text=True, timeout=10)
        
        if result.returncode == 0:
            data = json.loads(result.stdout)
            metadata = {}
            
            # Extract date from format tags
            format_tags = data.get('format', {}).get('tags', {})
            
            # Try different date fields (case-insensitive)
            date_fields = ['creation_time', 'date', 'com.apple.quicktime.creationdate']
            date_str = None
            
            for field in date_fields:
                for key, value in format_tags.items():
                    if key.lower() == field.lower():
                        date_str = value
                        break
                if date_str:
                    break
            
            if date_str:
                # Parse ISO format date
                try:
                    # Handle ISO 8601 format with timezone
                    if 'T' in date_str:
                        date_str = date_str.split('.')[0].replace('Z', '')  # Remove microseconds and Z
                        metadata['date'] = date_str
                except Exception:
                    pass
            
            # Extract GPS data from location tags
            location_str = None
            for key, value in format_tags.items():
                if 'location' in key.lower():
                    location_str = value
                    break
            
            if location_str:
                # Parse location string like "+37.7749-122.4194/" or similar formats
                gps_match = re.search(r'([+-]?\d+\.?\d*)\s*([+-]?\d+\.?\d*)', location_str)
                if gps_match:
                    try:
                        lat = float(gps_match.group(1))
                        lon = float(gps_match.group(2))
                        metadata['latitude'] = lat
                        metadata['longitude'] = lon
                    except (ValueError, IndexError):
                        pass
            
            return metadata if metadata else None
            
    except (subprocess.TimeoutExpired, subprocess.CalledProcessError, FileNotFoundError, json.JSONDecodeError):
        pass
    
    return None


def extract_video_metadata_exiftool(video_path):
    """Extract metadata from video using exiftool.
    
    Args:
        video_path: Path to video file
        
    Returns:
        dict with 'date', 'latitude', 'longitude' or None
    """
    try:
        cmd = ['exiftool', '-json', '-G', str(video_path)]
        result = subprocess.run(cmd, capture_output=True, text=True, timeout=10)
        
        if result.returncode == 0:
            data = json.loads(result.stdout)
            if data and len(data) > 0:
                tags = data[0]
                metadata = {}
                
                # Extract date - try various fields
                date_fields = [
                    'QuickTime:CreateDate',
                    'QuickTime:CreationDate',
                    'QuickTime:MediaCreateDate',
                    'Keys:CreationDate',
                    'XMP:CreateDate',
                    'File:FileModifyDate'
                ]
                
                for field in date_fields:
                    if field in tags and tags[field]:
                        date_str = tags[field]
                        try:
                            # Convert exiftool date format to ISO
                            # Format: "2025:07:31 13:09:55"
                            if ':' in date_str and ' ' in date_str:
                                date_str = date_str.replace(':', '-', 2)  # Replace first two colons
                                metadata['date'] = date_str.replace(' ', 'T')
                                break
                        except Exception:
                            pass
                
                # Extract GPS coordinates
                lat = None
                lon = None
                
                # Try QuickTime:GPSCoordinates (format: "28 deg 35' 59.28" N, 94 deg 8' 5.64" E, altitude...")
                if 'QuickTime:GPSCoordinates' in tags:
                    gps_str = tags['QuickTime:GPSCoordinates']
                    # Split by comma to separate lat, lon, altitude
                    parts = [p.strip() for p in gps_str.split(',')]
                    if len(parts) >= 2:
                        lat = convert_dms_to_decimal(parts[0])
                        lon = convert_dms_to_decimal(parts[1])
                
                # Try Keys:GPSCoordinates (simpler format: "37.7749, -122.4194")
                if lat is None and 'Keys:GPSCoordinates' in tags:
                    gps_str = tags['Keys:GPSCoordinates']
                    # Parse formats like "37.7749, -122.4194" or "+37.7749-122.4194"
                    gps_match = re.search(r'([+-]?\d+\.?\d*)[,\s]+([+-]?\d+\.?\d*)', gps_str)
                    if gps_match:
                        try:
                            lat = float(gps_match.group(1))
                            lon = float(gps_match.group(2))
                        except ValueError:
                            pass
                
                # Try Composite GPS (may be in DMS format)
                if lat is None and 'Composite:GPSLatitude' in tags:
                    lat_str = str(tags['Composite:GPSLatitude'])
                    # Try direct float conversion first
                    try:
                        lat = float(lat_str)
                    except (ValueError, TypeError):
                        # Try DMS parsing
                        lat = convert_dms_to_decimal(lat_str)
                
                if lon is None and 'Composite:GPSLongitude' in tags:
                    lon_str = str(tags['Composite:GPSLongitude'])
                    # Try direct float conversion first
                    try:
                        lon = float(lon_str)
                    except (ValueError, TypeError):
                        # Try DMS parsing
                        lon = convert_dms_to_decimal(lon_str)
                
                if lat is not None and lon is not None:
                    metadata['latitude'] = lat
                    metadata['longitude'] = lon
                
                return metadata if metadata else None
                
    except (subprocess.TimeoutExpired, subprocess.CalledProcessError, FileNotFoundError, json.JSONDecodeError):
        pass
    
    return None


def get_video_metadata(video_path):
    """Extract metadata from video file.
    
    Uses both ffprobe and exiftool, preferring exiftool for GPS coordinates.
    
    Args:
        video_path: Path to video file
        
    Returns:
        dict with 'date', 'latitude', 'longitude' or None
    """
    ffprobe_metadata = None
    exiftool_metadata = None
    
    # Try ffprobe first (faster, good for dates)
    ffprobe_metadata = extract_video_metadata_ffprobe(video_path)
    
    # Try exiftool (more reliable for GPS)
    exiftool_metadata = extract_video_metadata_exiftool(video_path)
    
    # Merge results, preferring exiftool for GPS coordinates
    metadata = {}
    
    # Prefer exiftool for GPS (more accurate DMS parsing)
    if exiftool_metadata and 'latitude' in exiftool_metadata:
        metadata['latitude'] = exiftool_metadata['latitude']
        metadata['longitude'] = exiftool_metadata['longitude']
    elif ffprobe_metadata and 'latitude' in ffprobe_metadata:
        metadata['latitude'] = ffprobe_metadata['latitude']
        metadata['longitude'] = ffprobe_metadata['longitude']
    
    # Use ffprobe date if available, otherwise exiftool
    if ffprobe_metadata and 'date' in ffprobe_metadata:
        metadata['date'] = ffprobe_metadata['date']
    elif exiftool_metadata and 'date' in exiftool_metadata:
        metadata['date'] = exiftool_metadata['date']
    
    return metadata if metadata else None


def get_video_gps(video_path):
    """Extract GPS coordinates from video.
    
    Args:
        video_path: Path to video file
        
    Returns:
        Tuple of (latitude, longitude) or (None, None)
    """
    metadata = get_video_metadata(video_path)
    if metadata:
        lat = metadata.get('latitude')
        lon = metadata.get('longitude')
        return lat, lon
    return None, None


def get_video_date(video_path):
    """Extract creation date from video.
    
    Args:
        video_path: Path to video file
        
    Returns:
        ISO format date string or None
    """
    metadata = get_video_metadata(video_path)
    if metadata:
        return metadata.get('date')
    return None
