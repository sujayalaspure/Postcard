"""Video metadata extraction using subprocess and exiftool fallback."""

import subprocess
import json
import re
from datetime import datetime
from pathlib import Path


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
                
                # Try QuickTime GPS
                if 'Keys:GPSCoordinates' in tags:
                    gps_str = tags['Keys:GPSCoordinates']
                    # Parse formats like "37.7749, -122.4194" or "+37.7749-122.4194"
                    gps_match = re.search(r'([+-]?\d+\.?\d*)[,\s]+([+-]?\d+\.?\d*)', gps_str)
                    if gps_match:
                        try:
                            lat = float(gps_match.group(1))
                            lon = float(gps_match.group(2))
                        except ValueError:
                            pass
                
                # Try Composite GPS
                if lat is None and 'Composite:GPSLatitude' in tags:
                    try:
                        lat = float(tags['Composite:GPSLatitude'])
                    except (ValueError, TypeError):
                        pass
                
                if lon is None and 'Composite:GPSLongitude' in tags:
                    try:
                        lon = float(tags['Composite:GPSLongitude'])
                    except (ValueError, TypeError):
                        pass
                
                if lat is not None and lon is not None:
                    metadata['latitude'] = lat
                    metadata['longitude'] = lon
                
                return metadata if metadata else None
                
    except (subprocess.TimeoutExpired, subprocess.CalledProcessError, FileNotFoundError, json.JSONDecodeError):
        pass
    
    return None


def get_video_metadata(video_path):
    """Extract metadata from video file.
    
    Tries ffprobe first, then falls back to exiftool.
    
    Args:
        video_path: Path to video file
        
    Returns:
        dict with 'date', 'latitude', 'longitude' or None
    """
    # Try ffprobe first (faster)
    metadata = extract_video_metadata_ffprobe(video_path)
    
    # Fall back to exiftool if ffprobe didn't get what we need
    if not metadata or ('latitude' not in metadata and 'date' not in metadata):
        exiftool_metadata = extract_video_metadata_exiftool(video_path)
        if exiftool_metadata:
            if not metadata:
                metadata = exiftool_metadata
            else:
                # Merge metadata, preferring exiftool for GPS if available
                if 'latitude' in exiftool_metadata:
                    metadata['latitude'] = exiftool_metadata['latitude']
                if 'longitude' in exiftool_metadata:
                    metadata['longitude'] = exiftool_metadata['longitude']
                if 'date' not in metadata and 'date' in exiftool_metadata:
                    metadata['date'] = exiftool_metadata['date']
    
    return metadata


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
