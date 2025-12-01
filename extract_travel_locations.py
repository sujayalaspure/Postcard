#!/usr/bin/env python3
"""
Extract location data from photos and videos to create a travel recap CSV.
Groups locations by city and month.
"""

import os
import csv
from datetime import datetime
from pathlib import Path
from collections import defaultdict
import re

try:
    from PIL import Image
    from PIL.ExifTags import TAGS, GPSTAGS
except ImportError:
    print("\n" + "="*60)
    print("ERROR: PIL/Pillow not found")
    print("="*60)
    print("\nPlease install required packages by running:")
    print("  pip3 install --user Pillow geopy pillow-heif")
    print("\nOr if you prefer using a virtual environment:")
    print("  python3 -m venv venv")
    print("  source venv/bin/activate")
    print("  pip install Pillow geopy pillow-heif")
    print("\nThen run this script again.\n")
    exit(1)

# Try to import HEIF support
try:
    from pillow_heif import register_heif_opener
    register_heif_opener()
    HEIF_SUPPORT = True
except ImportError:
    HEIF_SUPPORT = False
    print("Note: HEIC/HEIF support not available. Install pillow-heif for HEIC support.")
    print("      Run: pip install pillow-heif\n")

try:
    from geopy.geocoders import Nominatim
    from geopy.exc import GeocoderTimedOut, GeocoderServiceError
except ImportError:
    print("\n" + "="*60)
    print("ERROR: geopy not found")
    print("="*60)
    print("\nPlease install required packages by running:")
    print("  pip3 install --user Pillow geopy")
    print("\nOr if you prefer using a virtual environment:")
    print("  python3 -m venv venv")
    print("  source venv/bin/activate")
    print("  pip install Pillow geopy")
    print("\nThen run this script again.\n")
    exit(1)


def get_exif_data(image_path):
    """Extract EXIF data from an image."""
    try:
        image = Image.open(image_path)
        # Try getexif() first (newer method)
        exif_data = image.getexif()
        if exif_data and len(exif_data) > 0:
            # Return the Exif object directly, it works like a dict
            return exif_data
        # Fall back to old method
        exif_data = image._getexif()
        if exif_data:
            return exif_data
        return None
    except Exception as e:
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
                    sub_decoded = GPSTAGS.get(gps_tag, gps_tag)
                    gps_info[sub_decoded] = gps_value
            else:
                # It might be an IFD object
                try:
                    for gps_tag in value:
                        sub_decoded = GPSTAGS.get(gps_tag, gps_tag)
                        gps_info[sub_decoded] = value[gps_tag]
                except:
                    pass
    
    return gps_info if gps_info else None


def convert_to_degrees(value):
    """Convert GPS coordinates to degrees."""
    # Handle both tuple and direct numeric values
    if isinstance(value, (int, float)):
        return float(value)
    
    # Handle tuple/list of (degrees, minutes, seconds)
    try:
        if len(value) == 3:
            d, m, s = value
            return float(d) + (float(m) / 60.0) + (float(s) / 3600.0)
        elif len(value) == 1:
            return float(value[0])
    except (TypeError, ValueError):
        pass
    
    return float(value)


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
            if lat_ref == 'S':
                lat = -lat
            
            lon = convert_to_degrees(lon)
            if lon_ref == 'W':
                lon = -lon
            
            return lat, lon
    except Exception as e:
        return None, None
    
    return None, None


def get_location_from_coordinates(lat, lon, geolocator):
    """Get city name from coordinates using reverse geocoding."""
    try:
        location = geolocator.reverse(f"{lat}, {lon}", language='en', timeout=10)
        if location and location.raw.get('address'):
            address = location.raw['address']
            
            # Check if it's a major city
            major_city = is_major_city(location.raw)
            
            # Try to get city from various fields
            city = (address.get('city') or 
                   address.get('town') or 
                   address.get('village') or 
                   address.get('municipality') or
                   address.get('county') or
                   address.get('state'))
            
            country = address.get('country', '')
            
            # If it's a major city, just return the city name
            if major_city and city:
                location_str = f"{city}, {country}" if country else city
                return f"🏙️ {location_str}"
            
            # For smaller places, return as before
            if city:
                return f"{city}, {country}" if country else city
            elif country:
                return country
        return None
    except (GeocoderTimedOut, GeocoderServiceError) as e:
        print(f"  Geocoding error: {e}")
        return None
    except Exception as e:
        return None


def get_date_from_exif(exif_data):
    """Extract date from EXIF data."""
    if not exif_data:
        return None
    
    for tag, value in exif_data.items():
        decoded = TAGS.get(tag, tag)
        if decoded in ['DateTimeOriginal', 'DateTime', 'DateTimeDigitized']:
            try:
                # Format: 'YYYY:MM:DD HH:MM:SS'
                date_obj = datetime.strptime(str(value), '%Y:%m:%d %H:%M:%S')
                return date_obj
            except:
                continue
    
    return None


def get_date_from_filename(filename):
    """Try to extract date from filename patterns."""
    # Common patterns: IMG_20231225, 2023-12-25, 20231225, etc.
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


def is_major_city(address_data):
    """Check if location is a major city based on address components."""
    if not address_data:
        return False
    
    # List of major Indian cities (you can expand this)
    major_cities = {
        'mumbai', 'delhi', 'bangalore', 'bengaluru', 'hyderabad', 
        'chennai', 'kolkata', 'pune', 'ahmedabad', 'surat',
        'jaipur', 'lucknow', 'kanpur', 'nagpur', 'indore',
        'thane', 'bhopal', 'visakhapatnam', 'pimpri-chinchwad', 'patna',
        'vadodara', 'ghaziabad', 'ludhiana', 'agra', 'nashik',
        'kochi', 'cochin', 'thiruvananthapuram', 'trivandrum'
    }
    
    address = address_data.get('address', {})
    city = (address.get('city') or 
           address.get('town') or 
           address.get('village') or 
           address.get('municipality') or
           address.get('state_district', '')).lower()
    
    # Check if it's in major cities list
    if any(major in city for major in major_cities):
        return True
    
    # Check population rank (if available)
    if address.get('type') == 'city' and address.get('importance', 0) > 0.6:
        return True
    
    return False


def normalize_location(location):
    """Normalize location names to merge similar locations."""
    if not location:
        return None
    
    # Remove extra spaces and standardize
    location = ' '.join(location.split())
    
    # You can add custom mappings here for known variations
    # Example: "New York City" -> "New York"
    
    return location


def process_media_files(folder_paths):
    """Process all media files in the folders and extract location data."""
    supported_extensions = {'.jpg', '.jpeg', '.png', '.heic', '.heif', '.tiff', '.tif', '.dng', '.cr2', '.nef', '.arw'}
    
    geolocator = Nominatim(user_agent="year_recap_location_extractor")
    location_data = defaultdict(lambda: defaultdict(lambda: {'folders': set(), 'coords': [], 'photos': []}))  # {month: {location: {'folders': set(), 'coords': [(lat,lon)], 'photos': []}}}
    
    # Handle single path or multiple paths
    if isinstance(folder_paths, str):
        folder_paths = [folder_paths]
    
    print(f"\nProcessing files from {len(folder_paths)} location(s):")
    for fp in folder_paths:
        print(f"  - {fp}")
    print("-" * 60)
    
    # Collect all media files from all paths
    media_files = []
    for folder_path in folder_paths:
        files = list(Path(folder_path).rglob('*'))
        media_files.extend([f for f in files if f.suffix.lower() in supported_extensions and f.is_file()])
    
    print(f"Found {len(media_files)} media files to process\n")
    
    processed = 0
    with_location = 0
    skipped = 0
    cache = {}  # Cache for reverse geocoding: {cache_key: location_name}
    cache_coords = defaultdict(list)  # Track all coords in each cache region: {cache_key: [(lat, lon), ...]}
    
    for idx, file_path in enumerate(media_files, 1):
        if idx % 100 == 0 or idx == len(media_files):
            print(f"Progress: {idx}/{len(media_files)} files | Found: {with_location} locations", end='\r')
        
        try:
            # Get EXIF data
            exif_data = get_exif_data(file_path)
            
            if not exif_data:
                skipped += 1
                continue
            
            # Get GPS coordinates
            gps_info = get_gps_info(exif_data)
            lat, lon = get_lat_lon(gps_info)
            
            if not lat or not lon:
                processed += 1
                continue
            
            # Get date
            date_obj = get_date_from_exif(exif_data)
            if not date_obj:
                date_obj = get_date_from_filename(file_path.name)
            if not date_obj:
                # Use file modification time as last resort
                date_obj = datetime.fromtimestamp(file_path.stat().st_mtime)
            
            # Round coordinates for caching (to nearest 0.5 degree ~ 50km accuracy)
            cache_key = (round(lat * 2) / 2, round(lon * 2) / 2)
            
            # Store coordinates for this cache region
            cache_coords[cache_key].append((lat, lon))
            
            # Always use cached location if available
            if cache_key in cache:
                location = cache[cache_key]
            else:
                # First time seeing this region - geocode it
                location = get_location_from_coordinates(lat, lon, geolocator)
                location = normalize_location(location)
                cache[cache_key] = location
            
            if location:
                month = date_obj.strftime('%B %Y')  # e.g., "December 2023"
                folder = str(file_path.parent)
                location_data[month][location]['folders'].add(folder)
                location_data[month][location]['coords'].append((lat, lon))
                location_data[month][location]['photos'].append(str(file_path))
                with_location += 1
                    
            processed += 1
            
        except Exception as e:
            continue
    
    print(f"\n\n{'-' * 60}")
    print(f"Total files found: {len(media_files)}")
    print(f"Processed: {processed} files")
    print(f"Files with location: {with_location}")
    print(f"Skipped (no EXIF): {skipped}")
    print(f"Unique cache regions: {len(cache)}")
    print(f"{'-' * 60}\n")
    
    # Refine cache: for each cache region, find the most common actual location
    print("Refining locations based on photo density...")
    location_updates = {}  # Track old -> new location mappings
    
    for cache_key, coords_list in cache_coords.items():
        if len(coords_list) > 1:
            # Find the center of mass (most common location)
            from collections import Counter
            
            # Group coordinates by 0.01 degree (about 1km) to find clusters
            coord_clusters = Counter()
            for lat, lon in coords_list:
                cluster_key = (round(lat, 2), round(lon, 2))
                coord_clusters[cluster_key] += 1
            
            # Get the most common cluster
            if coord_clusters:
                most_common_cluster, count = coord_clusters.most_common(1)[0]
                
                # Re-geocode using the center of the most common cluster if different from first
                first_coord = coords_list[0]
                first_cluster = (round(first_coord[0], 2), round(first_coord[1], 2))
                
                if most_common_cluster != first_cluster and count > len(coords_list) * 0.3:
                    # Re-geocode if the most common cluster has at least 30% of photos
                    new_location = get_location_from_coordinates(
                        most_common_cluster[0], most_common_cluster[1], geolocator
                    )
                    new_location = normalize_location(new_location)
                    
                    if new_location and new_location != cache[cache_key]:
                        old_location = cache[cache_key]
                        location_updates[old_location] = new_location
                        print(f"  Updated {cache_key}: {old_location} -> {new_location} (based on {count}/{len(coords_list)} photos)")
    
    # Update location_data with refined locations
    if location_updates:
        print("\nApplying location updates to data...")
        updated_location_data = defaultdict(lambda: defaultdict(lambda: {'folders': set(), 'coords': [], 'photos': []}))
        
        for month, locations_dict in location_data.items():
            for old_location, data in locations_dict.items():
                # Use updated location name if available, otherwise keep old
                new_location = location_updates.get(old_location, old_location)
                # Merge folders, coords, and photos for this location
                updated_location_data[month][new_location]['folders'].update(data['folders'])
                updated_location_data[month][new_location]['coords'].extend(data['coords'])
                updated_location_data[month][new_location]['photos'].extend(data['photos'])
        
        location_data = updated_location_data
    
    print(f"{'-' * 60}\n")
    
    return location_data


def write_csv(location_data, output_file):
    """Write location data to CSV file."""
    # Sort by date
    def month_sort_key(month_str):
        try:
            return datetime.strptime(month_str, '%B %Y')
        except:
            return datetime.min
    
    sorted_months = sorted(location_data.keys(), key=month_sort_key)
    
    with open(output_file, 'w', newline='', encoding='utf-8') as csvfile:
        writer = csv.writer(csvfile)
        writer.writerow(['month', 'location', 'latitude', 'longitude', 'folder_paths', 'photos'])
        
        for month in sorted_months:
            locations = sorted(location_data[month].keys())
            for location in locations:
                data = location_data[month][location]
                folders = sorted(data['folders'])
                folders_str = '\n'.join(folders)
                
                # Calculate average coordinates for this location
                coords = data['coords']
                if coords:
                    avg_lat = sum(lat for lat, lon in coords) / len(coords)
                    avg_lon = sum(lon for lat, lon in coords) / len(coords)
                else:
                    avg_lat, avg_lon = '', ''
                
                # Get photo paths
                photos = sorted(data['photos'])
                photos_str = '\n'.join(photos)
                
                writer.writerow([month, location, avg_lat, avg_lon, folders_str, photos_str])
    
    print(f"CSV file created: {output_file}")
    total_entries = sum(len(locs) for locs in location_data.values())
    print(f"Total entries: {total_entries}")


def test_file(file_path):
    """Test a single file to see what data it contains."""
    print(f"\n{'='*60}")
    print(f"Testing file: {file_path}")
    print(f"{'='*60}")
    
    try:
        image = Image.open(file_path)
        print(f"✓ File opened successfully")
        print(f"  Format: {image.format}")
        print(f"  Size: {image.size}")
        print(f"  Mode: {image.mode}")
        
        # Try new method
        exif = image.getexif()
        if exif:
            print(f"\n✓ EXIF data found (getexif): {len(exif)} tags")
            # Check for GPS
            if 34853 in exif:  # GPSInfo tag
                print(f"  ✓ GPS data found!")
                gps_ifd = exif.get_ifd(34853)
                for tag, value in gps_ifd.items():
                    tag_name = GPSTAGS.get(tag, tag)
                    print(f"    {tag_name}: {value}")
                
                # Test reverse geocoding
                print(f"\n  Testing reverse geocoding...")
                gps_info = get_gps_info(exif)
                lat, lon = get_lat_lon(gps_info)
                if lat and lon:
                    print(f"    Coordinates: ({lat:.6f}, {lon:.6f})")
                    geolocator = Nominatim(user_agent="year_recap_location_extractor")
                    location = get_location_from_coordinates(lat, lon, geolocator)
                    if location:
                        print(f"    ✓ Resolved location: {location}")
                    else:
                        print(f"    ✗ Could not resolve location")
                else:
                    print(f"    ✗ Could not parse GPS coordinates")
            else:
                print(f"  ✗ No GPS data (tag 34853 not found)")
                print(f"  Available tags: {list(exif.keys())[:10]}...")
        
        # Try old method
        try:
            old_exif = image._getexif()
            if old_exif:
                print(f"\n✓ EXIF data found (_getexif): {len(old_exif)} tags")
                if 'GPSInfo' in [TAGS.get(tag, tag) for tag in old_exif.keys()]:
                    print(f"  ✓ GPS data found!")
            else:
                print(f"\n✗ No EXIF data (_getexif)")
        except AttributeError:
            print(f"\n✗ _getexif() not supported for this file format (but getexif worked)")
            
    except Exception as e:
        print(f"✗ Error: {e}")


def main():
    """Main function."""
    print("=" * 60)
    print("Travel Location Extractor")
    print("=" * 60)
    
    # Ask for folder paths
    print("\nEnter folder paths (one per line, press Enter twice when done):")
    print("Or press Enter once to use test path")
    
    folder_paths = []
    while True:
        path = input().strip()
        if not path:
            break
        folder_paths.append(path)
    
    # Use test path if empty
    if not folder_paths:
        folder_paths = ["/Volumes/SujaySSD/trips/2025/Varakala_simmi"]
        print(f"Using test path: {folder_paths[0]}")
    
    # Clean and validate paths
    validated_paths = []
    for folder_path in folder_paths:
        # Remove quotes if present
        folder_path = folder_path.strip('"').strip("'")
        
        # Validate path
        if not os.path.exists(folder_path):
            print(f"Warning: Path does not exist, skipping: {folder_path}")
            continue
        
        # If it's a single file, test it
        if os.path.isfile(folder_path):
            test_file(folder_path)
            return
        
        if not os.path.isdir(folder_path):
            print(f"Warning: Path is not a directory, skipping: {folder_path}")
            continue
        
        validated_paths.append(folder_path)
    
    if not validated_paths:
        print("Error: No valid paths provided")
        return
    
    folder_path = validated_paths  # Now it's a list
    
    # Process files
    location_data = process_media_files(folder_path)
    
    if not location_data:
        print("\nNo location data found in any of the files.")
        return
    
    # Generate output filename
    output_file = os.path.join(os.path.dirname(os.path.abspath(__file__)), 
                               'travel_locations.csv')
    
    # Write CSV
    write_csv(location_data, output_file)
    
    print(f"\n{'=' * 60}")
    print("Processing complete!")
    print(f"{'=' * 60}\n")


if __name__ == "__main__":
    main()
