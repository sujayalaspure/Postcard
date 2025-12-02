#!/usr/bin/env python3
"""
Extract location data from photos and videos to create a travel recap CSV.
Groups locations by city and month.
"""

import sys

try:
    from geopy.geocoders import Nominatim
except ImportError:
    print("\n" + "="*60)
    print("ERROR: geopy not found")
    print("="*60)
    print("\nPlease install required packages by running:")
    print("  pip3 install --user Pillow geopy pillow-heif")
    print("\nOr if you prefer using a virtual environment:")
    print("  python3 -m venv venv")
    print("  source venv/bin/activate")
    print("  pip install Pillow geopy pillow-heif")
    print("\nThen run this script again.\n")
    sys.exit(1)

try:
    from lib.extractor import LocationExtractor
    from lib.csv_writer import write_location_csv, print_summary
    from lib.file_scanner import validate_paths
except ImportError as e:
    print("\n" + "="*60)
    print("ERROR: Unable to import required modules")
    print("="*60)
    print(f"\n{e}\n")
    print("Make sure you're running from the correct directory and all")
    print("dependencies are installed.\n")
    sys.exit(1)


def test_file(file_path):
    """Test a single file to see what data it contains."""
    from lib.exif_handler import get_exif_data, get_gps_info, get_lat_lon
    from lib.geocoding import get_location_from_coordinates
    from PIL.ExifTags import GPSTAGS
    
    print(f"\n{'='*60}")
    print(f"Testing file: {file_path}")
    print(f"{'='*60}")
    
    try:
        from PIL import Image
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
            else:
                print(f"\n✗ No EXIF data (_getexif)")
        except AttributeError:
            print(f"\n✗ _getexif() not supported for this file format (but getexif worked)")
            
    except Exception as e:
        print(f"✗ Error: {e}")


def process_media_files(folder_paths, progress_callback=None):
    """Main entry point for processing media files.
    
    Args:
        folder_paths: Single path string or list of path strings
        progress_callback: Optional callback function(scanned, total)
        
    Returns:
        Dictionary of location data organized by month and location
    """
    # Validate paths first
    validated_paths = validate_paths(folder_paths)
    if not validated_paths:
        print("Error: No valid paths provided")
        return {}
    
    # Initialize geolocator
    geolocator = Nominatim(user_agent="travel-location-extractor")
    
    # Create extractor and process files
    extractor = LocationExtractor(geolocator, progress_callback)
    location_data = extractor.process_files(validated_paths)
    
    return location_data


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
    
    # Process files
    location_data = process_media_files(folder_paths)
    
    if not location_data:
        print("\nNo location data found in any of the files.")
        return
    
    # Print summary
    print_summary(location_data)
    
    # Write CSV
    output_file = 'travel_locations.csv'
    csv_path = write_location_csv(location_data, output_file)
    
    print(f"Created: {csv_path}")
    print(f"\n{'=' * 60}")
    print("Processing complete!")
    print(f"{'=' * 60}\n")


if __name__ == "__main__":
    main()
