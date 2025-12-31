#!/usr/bin/env python3
"""
Visualize travel locations on an interactive map with clusters and radius circles.
Reads from travel_locations.csv and creates an interactive HTML map.
"""

import csv
import os
from pathlib import Path

try:
    import folium
    from folium.plugins import MarkerCluster
except ImportError:
    print("\n" + "="*60)
    print("ERROR: folium not found")
    print("="*60)
    print("\nPlease install folium by running:")
    print("  pip install folium")
    print("\nThen run this script again.\n")
    exit(1)

try:
    from geopy.geocoders import Nominatim
except ImportError:
    print("\n" + "="*60)
    print("ERROR: geopy not found")
    print("="*60)
    print("\nPlease install geopy by running:")
    print("  pip install geopy")
    print("\nThen run this script again.\n")
    exit(1)


def get_coordinates_from_location(location_name, geolocator):
    """Get latitude and longitude from location name."""
    try:
        location = geolocator.geocode(location_name, timeout=10)
        if location:
            return location.latitude, location.longitude
        return None, None
    except Exception as e:
        print(f"  Error geocoding {location_name}: {e}")
        return None, None


def parse_csv(csv_file):
    """Parse the travel locations CSV file."""
    locations = []
    
    with open(csv_file, 'r', encoding='utf-8') as f:
        reader = csv.DictReader(f)
        for row in reader:
            # Get coordinates from CSV if available
            lat = float(row.get('latitude', 0)) if row.get('latitude') else None
            lon = float(row.get('longitude', 0)) if row.get('longitude') else None
            
            # Support both new cluster_id and old location formats
            cluster_id = row.get('cluster_id', row.get('location', 'unknown'))
            display_name = f"Cluster at ({lat:.4f}, {lon:.4f})" if lat and lon else cluster_id
            
            locations.append({
                'month': row['month'],
                'location': display_name,
                'cluster_id': cluster_id,
                'latitude': lat,
                'longitude': lon,
                'folders': row['folder_paths'].split('\n') if row['folder_paths'] else []
            })
    
    return locations


def create_map(locations, output_file='travel_map.html', radius_km=50):
    """Create an interactive map with location markers and radius circles."""
    
    print(f"\n{'='*60}")
    print("Creating Interactive Travel Map")
    print(f"{'='*60}\n")
    
    # Initialize geocoder
    geolocator = Nominatim(user_agent="year_recap_map_visualizer")
    
    # Get coordinates for all locations
    location_coords = {}
    need_geocoding = []
    
    print("Loading coordinates...")
    
    # First, try to use coordinates from CSV
    for loc in locations:
        loc_name = loc['location'].replace('🏙️ ', '')  # Remove emoji if present
        
        if loc_name not in location_coords:
            if loc['latitude'] and loc['longitude']:
                location_coords[loc_name] = (loc['latitude'], loc['longitude'])
                print(f"  ✓ {loc_name}: ({loc['latitude']:.4f}, {loc['longitude']:.4f}) [from CSV]")
            else:
                need_geocoding.append((loc_name, len(location_coords)))
    
    # Geocode any locations without coordinates
    if need_geocoding:
        print(f"\nGeocoding {len(need_geocoding)} locations without coordinates...")
        for loc_name, idx in need_geocoding:
            lat, lon = get_coordinates_from_location(loc_name, geolocator)
            if lat and lon:
                location_coords[loc_name] = (lat, lon)
                print(f"  [{idx+1}] {loc_name}: ({lat:.4f}, {lon:.4f})")
            else:
                print(f"  [{idx+1}] {loc_name}: Could not geocode")
    
    if not location_coords:
        print("\nNo valid coordinates found. Exiting.")
        return
    
    print(f"\nFound coordinates for {len(location_coords)} locations")
    
    # Calculate map center (average of all coordinates)
    avg_lat = sum(lat for lat, lon in location_coords.values()) / len(location_coords)
    avg_lon = sum(lon for lat, lon in location_coords.values()) / len(location_coords)
    
    # Create base map centered on average location
    m = folium.Map(
        location=[avg_lat, avg_lon],
        zoom_start=6,
        tiles='OpenStreetMap'
    )
    
    # Color scheme for months
    month_colors = {
        'January': 'blue', 'February': 'purple', 'March': 'green',
        'April': 'orange', 'May': 'red', 'June': 'pink',
        'July': 'lightblue', 'August': 'lightgreen', 'September': 'beige',
        'October': 'darkblue', 'November': 'darkred', 'December': 'darkgreen'
    }
    
    # Group locations by coordinates to avoid duplicate markers
    coord_data = {}  # {(lat, lon): [location_data]}
    
    for loc in locations:
        loc_name = loc['location'].replace('🏙️ ', '')
        if loc_name in location_coords:
            lat, lon = location_coords[loc_name]
            key = (round(lat, 4), round(lon, 4))
            if key not in coord_data:
                coord_data[key] = []
            coord_data[key].append(loc)
    
    # Add markers and circles for each location
    for (lat, lon), loc_list in coord_data.items():
        # Combine data for all visits to this location
        months = set()
        all_folders = []
        location_name = None
        
        for loc in loc_list:
            months.add(loc['month'])
            all_folders.extend(loc['folders'])
            if not location_name:
                location_name = loc['location']
        
        # Get color from first month
        first_month = sorted(months)[0]
        month_name = first_month.split()[0]  # Extract month name from "Month YYYY"
        color = month_colors.get(month_name, 'gray')
        
        # Create popup content
        popup_html = f"""
        <div style="font-family: Arial; font-size: 12px; min-width: 200px;">
            <h4 style="margin: 0 0 10px 0;">{location_name}</h4>
            <b>Visited in:</b><br>
            {'<br>'.join(sorted(months))}<br><br>
            <b>Number of folders:</b> {len(set(all_folders))}<br>
            <b>Total photos:</b> Multiple<br>
        </div>
        """
        
        # Add radius circle (50km default)
        folium.Circle(
            location=[lat, lon],
            radius=radius_km * 1000,  # Convert km to meters
            color=color,
            fill=True,
            fillColor=color,
            fillOpacity=0.15,
            opacity=0.5,
            popup=f"{radius_km}km radius around {location_name}"
        ).add_to(m)
        
        # Add marker
        folium.Marker(
            location=[lat, lon],
            popup=folium.Popup(popup_html, max_width=300),
            tooltip=location_name,
            icon=folium.Icon(color=color, icon='camera', prefix='fa')
        ).add_to(m)
    
    # Add legend
    legend_html = '''
    <div style="position: fixed; 
                bottom: 50px; right: 50px; width: 200px; height: auto; 
                background-color: white; z-index:9999; font-size:14px;
                border:2px solid grey; border-radius: 5px; padding: 10px">
    <h4 style="margin-top:0;">Travel Locations</h4>
    <p><i class="fa fa-circle" style="color:blue"></i> Jan-Mar</p>
    <p><i class="fa fa-circle" style="color:green"></i> Mar-Apr</p>
    <p><i class="fa fa-circle" style="color:red"></i> May-Jun</p>
    <p><i class="fa fa-circle" style="color:lightblue"></i> Jul-Sep</p>
    <p><i class="fa fa-circle" style="color:darkblue"></i> Oct-Dec</p>
    <p style="margin-top: 10px; font-size: 12px;">
        <b>Circles:</b> ''' + str(radius_km) + '''km radius<br>
        <b>Markers:</b> Exact locations
    </p>
    </div>
    '''
    m.get_root().html.add_child(folium.Element(legend_html))
    
    # Save map
    m.save(output_file)
    print(f"\n{'='*60}")
    print(f"Map created: {output_file}")
    print(f"Total locations plotted: {len(coord_data)}")
    print(f"Radius per location: {radius_km}km")
    print(f"{'='*60}\n")
    print("Open the HTML file in your browser to view the interactive map!")
    print(f"You can zoom, pan, and click markers for details.\n")


def main():
    """Main function."""
    print("="*60)
    print("Travel Map Visualizer")
    print("="*60)
    
    # Find CSV file
    script_dir = Path(__file__).parent
    csv_file = script_dir / 'travel_locations.csv'
    
    if not csv_file.exists():
        print(f"\nError: CSV file not found: {csv_file}")
        print("Please run extract_travel_locations.py first to generate the CSV.\n")
        return
    
    # Ask for radius
    radius_input = input("\nEnter cluster radius in km (default: 50): ").strip()
    radius_km = 50
    if radius_input:
        try:
            radius_km = float(radius_input)
        except ValueError:
            print("Invalid input, using default 50km")
    
    # Parse CSV
    print(f"\nReading locations from: {csv_file}")
    locations = parse_csv(csv_file)
    print(f"Found {len(locations)} location entries")
    
    # Create map
    output_file = script_dir / 'travel_map.html'
    create_map(locations, str(output_file), radius_km)


if __name__ == "__main__":
    main()
