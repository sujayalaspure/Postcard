"""CSV output writing utilities."""

import csv
from pathlib import Path
from collections import defaultdict


def write_location_csv(location_data, output_file='travel_locations.csv'):
    """Write location data to CSV file.
    
    Args:
        location_data: Dictionary of location data organized by month and location
        output_file: Name of the output CSV file
        
    Returns:
        Path to the created CSV file
    """
    output_path = Path(output_file)
    
    # Sort months chronologically
    from datetime import datetime
    month_order = sorted(
        location_data.keys(),
        key=lambda x: datetime.strptime(x, '%B %Y')
    )
    
    with open(output_path, 'w', newline='', encoding='utf-8') as csvfile:
        writer = csv.writer(csvfile)
        writer.writerow([
            'month', 'location', 'latitude', 'longitude', 'folder_paths', 'photos'
        ])
        
        for month in month_order:
            locations_dict = location_data[month]
            
            # Sort locations by photo count (descending)
            sorted_locations = sorted(
                locations_dict.items(),
                key=lambda x: len(x[1]['photos']),
                reverse=True
            )
            
            for location, data in sorted_locations:
                folders = list(data['folders'])
                coords = data['coords']
                photos = data['photos']
                
                # Calculate average coordinates
                avg_lat = sum(c[0] for c in coords) / len(coords)
                avg_lon = sum(c[1] for c in coords) / len(coords)
                
                # Format folder list (newline separated for compatibility)
                folders_str = '\n'.join(folders)
                
                # Format photo paths (newline separated for compatibility)
                photos_str = '\n'.join(photos)
                
                writer.writerow([
                    month, location, f"{avg_lat:.6f}", f"{avg_lon:.6f}",
                    folders_str, photos_str
                ])
    
    return output_path


def print_summary(location_data):
    """Print summary of extracted location data.
    
    Args:
        location_data: Dictionary of location data organized by month and location
    """
    from datetime import datetime
    
    print("\n" + "=" * 80)
    print("TRAVEL LOCATIONS SUMMARY")
    print("=" * 80 + "\n")
    
    # Sort months chronologically
    month_order = sorted(
        location_data.keys(),
        key=lambda x: datetime.strptime(x, '%B %Y')
    )
    
    total_photos = 0
    total_locations = 0
    
    for month in month_order:
        locations_dict = location_data[month]
        month_photos = sum(len(data['photos']) for data in locations_dict.values())
        total_photos += month_photos
        total_locations += len(locations_dict)
        
        print(f"{month:>20}: {len(locations_dict):2d} locations, {month_photos:4d} photos")
        
        # Sort locations by photo count
        sorted_locations = sorted(
            locations_dict.items(),
            key=lambda x: len(x[1]['photos']),
            reverse=True
        )
        
        for location, data in sorted_locations:
            photo_count = len(data['photos'])
            folder_count = len(data['folders'])
            print(f"  {'':>20}  → {location} ({photo_count} photos, {folder_count} folders)")
    
    print("\n" + "=" * 80)
    print(f"Total: {len(month_order)} months, {total_locations} locations, {total_photos} photos")
    print("=" * 80 + "\n")
