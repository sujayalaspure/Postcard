#!/usr/bin/env python3
"""
Web interface for Travel Location Extractor and Map Visualizer.
Run this script and open http://localhost:5000 in your browser.
"""

try:
    from flask import Flask, render_template, request, jsonify, send_file
except ImportError:
    print("\n" + "="*60)
    print("ERROR: Flask not found")
    print("="*60)
    print("\nPlease install Flask by running:")
    print("  pip install flask")
    print("\nThen run this script again.\n")
    exit(1)

import os
import sys
import subprocess
import threading
from pathlib import Path
import json

app = Flask(__name__)

# Global variable to track processing status
processing_status = {
    'running': False,
    'progress': '',
    'complete': False,
    'error': None,
    'start_time': None,
    'end_time': None,
    'duration': None
}


def run_extraction(paths):
    """Run the extraction script with given paths."""
    global processing_status
    import time
    
    def update_progress(message):
        """Helper to update progress with elapsed time."""
        elapsed = time.time() - start_time
        processing_status['progress'] = f"{message} (elapsed: {format_time(elapsed)})"
    
    def format_time(seconds):
        """Format seconds into readable time."""
        if seconds < 60:
            return f"{int(seconds)}s"
        elif seconds < 3600:
            mins = int(seconds / 60)
            secs = int(seconds % 60)
            return f"{mins}m {secs}s"
        else:
            hours = int(seconds / 3600)
            mins = int((seconds % 3600) / 60)
            return f"{hours}h {mins}m"
    
    try:
        start_time = time.time()
        processing_status['running'] = True
        processing_status['complete'] = False
        processing_status['error'] = None
        processing_status['start_time'] = start_time
        processing_status['end_time'] = None
        processing_status['duration'] = None
        processing_status['progress'] = 'Starting extraction...'
        
        # Import the extraction functions
        sys.path.insert(0, str(Path(__file__).parent))
        from extract_travel_locations import process_media_files, write_csv
        
        update_progress('📂 Scanning folders and reading files')
        
        # Process files
        location_data = process_media_files(paths)
        
        if not location_data:
            processing_status['error'] = 'No location data found in any of the files.'
            processing_status['running'] = False
            return
        
        update_progress(f'📝 Writing CSV with {len(location_data)} locations')
        
        # Generate output filename
        output_file = Path(__file__).parent / 'travel_locations.csv'
        write_csv(location_data, str(output_file))
        
        update_progress('🗺️ Generating interactive map')
        
        # Generate map
        from visualize_map import create_map, parse_csv
        
        locations = parse_csv(str(output_file))
        map_file = Path(__file__).parent / 'travel_map.html'
        create_map(locations, str(map_file), radius_km=50)
        
        end_time = time.time()
        duration = end_time - start_time
        processing_status['progress'] = '✅ Complete!'
        processing_status['complete'] = True
        processing_status['running'] = False
        processing_status['end_time'] = end_time
        processing_status['duration'] = duration
        
    except Exception as e:
        end_time = time.time()
        processing_status['error'] = str(e)
        processing_status['running'] = False
        processing_status['end_time'] = end_time
        if processing_status['start_time']:
            processing_status['duration'] = end_time - processing_status['start_time']


@app.route('/')
def index():
    """Render the main page."""
    return render_template('index.html')


@app.route('/extract', methods=['POST'])
def extract():
    """Handle extraction request."""
    global processing_status
    
    if processing_status['running']:
        return jsonify({'error': 'Extraction already in progress'}), 400
    
    data = request.json
    paths = data.get('paths', [])
    
    if not paths:
        return jsonify({'error': 'No paths provided'}), 400
    
    # Validate paths
    valid_paths = []
    for path in paths:
        path = path.strip()
        if path and os.path.exists(path) and os.path.isdir(path):
            valid_paths.append(path)
    
    if not valid_paths:
        return jsonify({'error': 'No valid paths provided'}), 400
    
    # Reset status
    import time
    processing_status = {
        'running': True,
        'progress': 'Starting...',
        'complete': False,
        'error': None,
        'start_time': time.time(),
        'end_time': None,
        'duration': None
    }
    
    # Run extraction in background thread
    thread = threading.Thread(target=run_extraction, args=(valid_paths,))
    thread.daemon = True
    thread.start()
    
    return jsonify({'success': True, 'message': 'Extraction started'})


@app.route('/status')
def status():
    """Get current processing status."""
    return jsonify(processing_status)


@app.route('/map')
def view_map():
    """Render the map view page with filters."""
    csv_file = Path(__file__).parent / 'travel_locations.csv'
    
    if not csv_file.exists():
        return "Map not yet generated. Please run extraction first.", 404
    
    return render_template('map_view.html')


@app.route('/locations')
def get_locations():
    """Get all locations from CSV."""
    csv_file = Path(__file__).parent / 'travel_locations.csv'
    
    if not csv_file.exists():
        return jsonify({'error': 'CSV not yet generated'}), 404
    
    import csv
    locations = []
    months = set()
    
    with open(csv_file, 'r', encoding='utf-8') as f:
        reader = csv.DictReader(f)
        for row in reader:
            lat = float(row.get('latitude', 0)) if row.get('latitude') else None
            lon = float(row.get('longitude', 0)) if row.get('longitude') else None
            
            if lat and lon:
                photos = row.get('photos', '').split('\n') if row.get('photos') else []
                photos = [p.strip() for p in photos if p.strip()]  # Filter empty lines
                
                locations.append({
                    'month': row['month'],
                    'location': row['location'],
                    'latitude': lat,
                    'longitude': lon,
                    'folders': row['folder_paths'].split('\n') if row['folder_paths'] else [],
                    'photo_count': len(photos),
                    'photos': photos
                })
                months.add(row['month'])
    
    return jsonify({
        'locations': locations,
        'months': sorted(list(months), key=lambda x: x.split()[-1] + x.split()[0])
    })


@app.route('/photo/<path:photo_path>')
def serve_photo(photo_path):
    """Serve a photo file."""
    try:
        # URL decode the path
        from urllib.parse import unquote
        decoded_path = unquote(photo_path)
        
        # Ensure absolute path starts with /
        if not decoded_path.startswith('/'):
            decoded_path = '/' + decoded_path
            
        if not os.path.exists(decoded_path) or not os.path.isfile(decoded_path):
            return f"Photo not found: {decoded_path}", 404
        
        # Check if it's a HEIC file that needs conversion
        if decoded_path.lower().endswith(('.heic', '.heif')):
            from PIL import Image
            from pillow_heif import register_heif_opener
            import io
            
            # Register HEIF opener
            register_heif_opener()
            
            # Open and convert HEIC to JPEG
            img = Image.open(decoded_path)
            
            # Convert to RGB if necessary
            if img.mode in ('RGBA', 'LA', 'P'):
                img = img.convert('RGB')
            
            # Save to bytes buffer as JPEG
            img_io = io.BytesIO()
            img.save(img_io, 'JPEG', quality=85)
            img_io.seek(0)
            
            return send_file(img_io, mimetype='image/jpeg')
        else:
            # Serve other image types directly
            return send_file(decoded_path)
            
    except Exception as e:
        return f"Error: {str(e)}", 500


@app.route('/csv')
def download_csv():
    """Download the generated CSV."""
    csv_file = Path(__file__).parent / 'travel_locations.csv'
    
    if not csv_file.exists():
        return "CSV not yet generated. Please run extraction first.", 404
    
    return send_file(str(csv_file), as_attachment=True)


@app.route('/generate_filtered_map', methods=['POST'])
def generate_filtered_map():
    """Generate a map with filtered locations and return HTML."""
    try:
        data = request.json
        locations = data.get('locations', [])
        selected_months = data.get('months', [])
        
        if not locations:
            return jsonify({'error': 'No locations provided'}), 400
        
        # Import folium and create map
        import folium
        
        # Calculate map center
        avg_lat = sum(loc['latitude'] for loc in locations) / len(locations)
        avg_lon = sum(loc['longitude'] for loc in locations) / len(locations)
        
        # Create map
        m = folium.Map(
            location=[avg_lat, avg_lon],
            zoom_start=6,
            tiles='OpenStreetMap'
        )
        
        # Color scheme
        month_colors = {
            'January': 'blue', 'February': 'purple', 'March': 'green',
            'April': 'orange', 'May': 'red', 'June': 'pink',
            'July': 'lightblue', 'August': 'lightgreen', 'September': 'beige',
            'October': 'darkblue', 'November': 'darkred', 'December': 'darkgreen'
        }
        
        # Group by coordinates
        coord_data = {}
        for loc in locations:
            key = (round(loc['latitude'], 4), round(loc['longitude'], 4))
            if key not in coord_data:
                coord_data[key] = []
            coord_data[key].append(loc)
        
        # Build JavaScript data for photos
        photo_data_js = {}
        for (lat, lon), loc_list in coord_data.items():
            location_name = loc_list[0]['location']
            all_photos = []
            for loc in loc_list:
                all_photos.extend(loc.get('photos', []))
            photo_data_js[location_name] = {
                'photos': all_photos,
                'month': ', '.join(sorted(set(loc['month'] for loc in loc_list)))
            }
        
        import json
        photo_data_json = json.dumps(photo_data_js)
        
        # Add markers
        for (lat, lon), loc_list in coord_data.items():
            months = set(loc['month'] for loc in loc_list)
            location_name = loc_list[0]['location']
            total_photos = sum(loc.get('photo_count', 0) for loc in loc_list)
            all_photos = []
            for loc in loc_list:
                all_photos.extend(loc.get('photos', []))
            
            first_month = sorted(months)[0]
            month_name = first_month.split()[0]
            color = month_colors.get(month_name, 'gray')
            
            # Create a safer location key for JavaScript
            location_key = location_name.replace("'", "\\'").replace('"', '\\"')
            months_str = ', '.join(sorted(months)).replace("'", "\\'").replace('"', '\\"')
            
            popup_html = f"""
            <div style="font-family: Arial; font-size: 12px; min-width: 200px;">
                <h4 style="margin: 0 0 10px 0;">{location_name}</h4>
                <b>Visited in:</b><br>
                {'<br>'.join(sorted(months))}<br><br>
                <div style="font-size: 14px; margin: 10px 0;">
                    <span style="font-size: 20px;">📸</span>
                    <span style="font-weight: bold; margin-left: 5px;">{total_photos}</span>
                    <span style="color: #666; margin-left: 3px;">photo{'s' if total_photos != 1 else ''}</span>
                </div>
                <button onclick="parent.showPhotosFromMap('{location_key}')" 
                        style="width: 100%; padding: 8px; background: linear-gradient(135deg, #667eea 0%, #764ba2 100%); 
                               color: white; border: none; border-radius: 4px; cursor: pointer; font-weight: 600;">
                    View Photos
                </button>
            </div>
            """
            
            # Add radius circle
            folium.Circle(
                location=[lat, lon],
                radius=50000,
                color=color,
                fill=True,
                fillColor=color,
                fillOpacity=0.15,
                opacity=0.5
            ).add_to(m)
            
            # Add marker with custom icon showing photo count
            icon_html = f"""
            <div style="position: relative; text-align: center; width: 40px; height: 50px;">
                <div style="position: absolute; top: 0; left: 50%; transform: translateX(-50%);
                            width: 35px; height: 35px; border-radius: 50% 50% 50% 0;
                            background: {color}; transform: translateX(-50%) rotate(-45deg);
                            box-shadow: 0 3px 6px rgba(0,0,0,0.4); border: 2px solid white;">
                </div>
                <i class="fa fa-camera" style="position: absolute; top: 8px; left: 50%; transform: translateX(-50%);
                                              font-size: 18px; color: white; z-index: 1;"></i>
                <div style="position: absolute; top: 38px; left: 50%; transform: translateX(-50%); 
                            background: white; color: {color}; font-weight: bold; font-size: 11px;
                            padding: 2px 6px; border-radius: 10px; border: 2px solid {color};
                            white-space: nowrap; box-shadow: 0 2px 4px rgba(0,0,0,0.3); z-index: 2;">
                    {total_photos}
                </div>
            </div>
            """
            
            folium.Marker(
                location=[lat, lon],
                popup=folium.Popup(popup_html, max_width=300),
                tooltip=location_name,
                icon=folium.DivIcon(html=icon_html, icon_size=(40, 60), icon_anchor=(20, 50))
            ).add_to(m)
        
        # Return map HTML directly with photo data
        map_html = m._repr_html_()
        
        # Inject photo data and click handler
        enhanced_html = f"""
        <script>
        window.locationPhotos = {photo_data_json};
        window.showPhotosCallback = function(location) {{
            const data = window.locationPhotos[location];
            if (data && window.parent && window.parent.showPhotos) {{
                window.parent.showPhotos(location, data.month, data.photos);
            }}
        }};
        </script>
        {map_html}
        """
        
        return jsonify({'success': True, 'html': enhanced_html, 'photoData': photo_data_js})
        
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@app.route('/filtered_map')
def view_filtered_map():
    """Serve the filtered map."""
    map_file = Path(__file__).parent / 'filtered_map.html'
    
    if not map_file.exists():
        return "Filtered map not yet generated.", 404
    
    return send_file(str(map_file))


if __name__ == '__main__':
    # Create templates directory if it doesn't exist
    templates_dir = Path(__file__).parent / 'templates'
    templates_dir.mkdir(exist_ok=True)
    
    # Create map view template
    map_view_html = '''<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Travel Map View</title>
    <style>
        * {
            margin: 0;
            padding: 0;
            box-sizing: border-box;
        }
        
        body {
            font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Arial, sans-serif;
            height: 100vh;
            display: flex;
            flex-direction: column;
            overflow: hidden;
        }
        
        .header {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            padding: 15px 20px;
            box-shadow: 0 2px 10px rgba(0,0,0,0.1);
        }
        
        .header h1 {
            font-size: 1.5em;
            margin-bottom: 5px;
        }
        
        .filter-bar {
            background: white;
            padding: 15px 20px;
            border-bottom: 2px solid #e0e0e0;
            display: flex;
            align-items: center;
            gap: 15px;
            flex-wrap: wrap;
        }
        
        .filter-label {
            font-weight: 600;
            color: #333;
        }
        
        .month-filters {
            display: flex;
            flex-wrap: wrap;
            gap: 8px;
            flex: 1;
        }
        
        .month-tag {
            padding: 6px 12px;
            background: white;
            border: 2px solid #ddd;
            border-radius: 20px;
            cursor: pointer;
            font-size: 0.85em;
            transition: all 0.2s;
        }
        
        .month-tag:hover {
            border-color: #667eea;
        }
        
        .month-tag.selected {
            /* Styles applied via JavaScript */
        }
        
        .filter-actions {
            display: flex;
            gap: 8px;
        }
        
        .btn-small {
            padding: 8px 16px;
            font-size: 0.85em;
            background: #666;
            color: white;
            border: none;
            border-radius: 6px;
            cursor: pointer;
            transition: background 0.2s;
        }
        
        .btn-small:hover {
            background: #555;
        }
        
        .btn-apply {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
        }
        
        .btn-apply:hover {
            background: linear-gradient(135deg, #5568d3 0%, #653a8b 100%);
        }
        
        .btn-back {
            background: #2196f3;
            text-decoration: none;
            display: inline-block;
            color: white;
            padding: 8px 16px;
            border-radius: 6px;
            font-size: 0.85em;
        }
        
        .btn-back:hover {
            background: #0b7dda;
        }
        
        .map-container {
            flex: 1;
            position: relative;
            overflow: hidden;
            display: flex;
        }
        
        #map {
            flex: 1;
            height: 100%;
            width: 100%;
        }
        
        .photo-panel {
            position: absolute;
            right: -100%;
            top: 0;
            bottom: 0;
            width: 400px;
            min-width: 300px;
            max-width: 90%;
            background: white;
            border-left: 2px solid #e0e0e0;
            display: flex;
            flex-direction: column;
            overflow: hidden;
            box-shadow: -2px 0 10px rgba(0,0,0,0.1);
            transition: right 0.3s ease;
        }
        
        .photo-panel.show {
            right: 0;
        }
        
        .resize-handle {
            position: absolute;
            left: 0;
            top: 0;
            bottom: 0;
            width: 6px;
            cursor: ew-resize;
            background: transparent;
            z-index: 10;
            transition: background 0.2s;
        }
        
        .resize-handle:hover,
        .resize-handle.active {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
        }
        
        .panel-header {
            padding: 20px;
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
        }
        
        .panel-header h3 {
            margin: 0 0 5px 0;
            font-size: 1.2em;
        }
        
        .panel-header p {
            margin: 0;
            opacity: 0.9;
            font-size: 0.9em;
        }
        
        .close-panel {
            position: absolute;
            top: 20px;
            right: 20px;
            background: rgba(255,255,255,0.2);
            border: none;
            color: white;
            width: 30px;
            height: 30px;
            border-radius: 50%;
            cursor: pointer;
            font-size: 18px;
            line-height: 1;
        }
        
        .close-panel:hover {
            background: rgba(255,255,255,0.3);
        }
        
        .photo-list {
            flex: 1;
            overflow-y: auto;
            overflow-x: hidden;
            padding: 20px;
            display: flex;
            flex-wrap: wrap;
            gap: 15px;
            align-content: flex-start;
        }
        
        .photo-list.single-column {
            flex-direction: column;
            flex-wrap: nowrap;
        }
        
        .photo-list.gallery-view-2 .photo-item {
            width: calc(50% - 8px);
            flex-shrink: 0;
        }
        
        .photo-list.gallery-view-3 .photo-item {
            width: calc(33.333% - 10px);
            flex-shrink: 0;
        }
        
        .photo-item {
            margin-bottom: 0;
            border-radius: 8px;
            overflow: hidden;
            box-shadow: 0 2px 8px rgba(0,0,0,0.1);
            background: #f9f9f9;
            display: flex;
            flex-direction: column;
        }
        
        .photo-list.single-column .photo-item {
            width: 100%;
            flex-shrink: 0;
        }
        
        .photo-item img {
            width: 100%;
            height: auto;
            display: block;
            cursor: pointer;
            transition: transform 0.2s;
            object-fit: cover;
        }
        
        .photo-item img:hover {
            transform: scale(1.02);
        }
        
        .photo-info {
            padding: 10px;
            padding-bottom: 5px;
            font-size: 0.85em;
            color: #666;
            word-break: break-all;
        }
        
        .photo-date {
            padding: 0 10px 10px 10px;
            font-size: 0.8em;
            color: #999;
            font-style: italic;
        }
        
        .photo-count {
            padding: 10px 20px;
            background: #f5f5f5;
            border-bottom: 1px solid #e0e0e0;
            font-size: 0.9em;
            color: #666;
            display: flex;
            justify-content: space-between;
            align-items: center;
        }
        
        .sort-controls {
            display: flex;
            gap: 5px;
            align-items: center;
        }
        
        .sort-controls select {
            padding: 4px 8px;
            border: 1px solid #ddd;
            border-radius: 4px;
            font-size: 0.85em;
            cursor: pointer;
        }
        
        .loading {
            position: absolute;
            top: 50%;
            left: 50%;
            transform: translate(-50%, -50%);
            text-align: center;
        }
        
        .spinner {
            border: 4px solid #f3f3f3;
            border-top: 4px solid #667eea;
            border-radius: 50%;
            width: 40px;
            height: 40px;
            animation: spin 1s linear infinite;
            margin: 0 auto 10px;
        }
        
        @keyframes spin {
            0% { transform: rotate(0deg); }
            100% { transform: rotate(360deg); }
        }
        
        .lightbox {
            display: none;
            position: fixed;
            top: 0;
            left: 0;
            right: 0;
            bottom: 0;
            background: rgba(0,0,0,0.95);
            z-index: 9999;
            justify-content: center;
            align-items: center;
        }
        
        .lightbox.show {
            display: flex;
        }
        
        .lightbox-content {
            position: relative;
            max-width: 90vw;
            max-height: 90vh;
            display: flex;
            align-items: center;
            justify-content: center;
        }
        
        .lightbox-content img {
            max-width: 100%;
            max-height: 90vh;
            object-fit: contain;
        }
        
        .lightbox-close {
            position: absolute;
            top: 20px;
            right: 20px;
            background: rgba(255,255,255,0.2);
            border: none;
            color: white;
            width: 40px;
            height: 40px;
            border-radius: 50%;
            cursor: pointer;
            font-size: 24px;
            line-height: 1;
            z-index: 10000;
        }
        
        .lightbox-close:hover {
            background: rgba(255,255,255,0.3);
        }
        
        .lightbox-nav {
            position: absolute;
            top: 50%;
            transform: translateY(-50%);
            background: rgba(255,255,255,0.2);
            border: none;
            color: white;
            width: 50px;
            height: 50px;
            border-radius: 50%;
            cursor: pointer;
            font-size: 24px;
            line-height: 1;
            transition: background 0.2s;
        }
        
        .lightbox-nav:hover {
            background: rgba(255,255,255,0.3);
        }
        
        .lightbox-nav.prev {
            left: 20px;
        }
        
        .lightbox-nav.next {
            right: 20px;
        }
        
        .lightbox-info {
            position: absolute;
            bottom: 20px;
            left: 50%;
            transform: translateX(-50%);
            background: rgba(0,0,0,0.7);
            color: white;
            padding: 10px 20px;
            border-radius: 20px;
            font-size: 0.9em;
        }
        
        .lightbox-title {
            position: absolute;
            top: 20px;
            left: 50%;
            transform: translateX(-50%);
            background: rgba(0,0,0,0.7);
            color: white;
            padding: 10px 20px;
            border-radius: 20px;
            font-size: 0.9em;
            max-width: 80%;
            text-align: center;
            word-break: break-all;
        }
    </style>
</head>
<body>
    <div class="header">
        <h1>🗺️ Travel Map View</h1>
    </div>
    
    <div class="filter-bar">
        <span class="filter-label">Filter by Month:</span>
        <div id="monthFilters" class="month-filters"></div>
        <div class="filter-actions">
            <button class="btn-small" onclick="selectAllMonths()">All</button>
            <button class="btn-small" onclick="clearAllMonths()">Clear</button>
            <button class="btn-small btn-apply" onclick="applyFilter()">Apply</button>
            <a href="/" class="btn-back">← Back</a>
        </div>
    </div>
    
    <div class="map-container">
        <div id="loading" class="loading">
            <div class="spinner"></div>
            <p id="loadingText">Loading map...</p>
            <p id="loadingDetail" style="font-size: 0.85em; color: #999; margin-top: 10px;"></p>
        </div>
        <div id="map"></div>
        
        <div id="photoPanel" class="photo-panel">
            <div class="resize-handle" id="resizeHandle"></div>
            <div class="panel-header">
                <button class="close-panel" onclick="closePhotoPanel()">×</button>
                <h3 id="panelLocation">Location</h3>
                <p id="panelMonth">Month</p>
            </div>
            <div class="photo-count" id="photoCount">
                <span id="photoCountText">0 photos</span>
            </div>
            <div class="photo-list single-column" id="photoList"></div>
        </div>
    </div>
    
    <!-- Lightbox for fullscreen photo view -->
    <div id="lightbox" class="lightbox">
        <button class="lightbox-close" onclick="closeLightbox()">×</button>
        <div class="lightbox-title" id="lightboxTitle">Image Name</div>
        <button class="lightbox-nav prev" onclick="navigateLightbox(-1)">‹</button>
        <button class="lightbox-nav next" onclick="navigateLightbox(1)">›</button>
        <div class="lightbox-content">
            <img id="lightboxImg" src="" alt="">
        </div>
        <div class="lightbox-info" id="lightboxInfo">1 / 10</div>
    </div>
    
    <script>
        let allLocations = [];
        let availableMonths = [];
        let selectedMonths = new Set();
        let locationPhotos = {};  // Store photos for each location
        
        // Load locations on page load
        window.addEventListener('load', () => {
            loadLocations();
        });
        
        function getMonthColor(month) {
            const monthName = month.split(' ')[0];
            const colors = {
                'January': '#2196f3', 'February': '#9c27b0', 'March': '#4caf50',
                'April': '#ff9800', 'May': '#f44336', 'June': '#e91e63',
                'July': '#03a9f4', 'August': '#8bc34a', 'September': '#f5deb3',
                'October': '#1565c0', 'November': '#c62828', 'December': '#2e7d32'
            };
            return colors[monthName] || '#999';
        }
        
        function sortMonths(months) {
            const monthOrder = {
                'January': 1, 'February': 2, 'March': 3, 'April': 4,
                'May': 5, 'June': 6, 'July': 7, 'August': 8,
                'September': 9, 'October': 10, 'November': 11, 'December': 12
            };
            
            return months.sort((a, b) => {
                const [monthA, yearA] = a.split(' ');
                const [monthB, yearB] = b.split(' ');
                
                // Sort by year descending, then by month descending
                if (yearA !== yearB) {
                    return yearB - yearA;
                }
                return monthOrder[monthB] - monthOrder[monthA];
            });
        }
        
        function loadLocations() {
            fetch('/locations')
                .then(response => response.json())
                .then(data => {
                    allLocations = data.locations;
                    availableMonths = sortMonths(data.months.slice());
                    selectedMonths = new Set(availableMonths);
                    
                    renderMonthFilters();
                    applyFilter();
                })
                .catch(error => {
                    console.error('Error loading locations:', error);
                    document.getElementById('loading').innerHTML = '<p>Error loading locations</p>';
                });
        }
        
        function renderMonthFilters() {
            const container = document.getElementById('monthFilters');
            container.innerHTML = '';
            
            availableMonths.forEach(month => {
                const tag = document.createElement('div');
                tag.className = 'month-tag selected';
                tag.textContent = month;
                const color = getMonthColor(month);
                tag.style.backgroundColor = color + '20';
                tag.style.color = '#333';
                tag.style.borderColor = color;
                tag.style.fontWeight = '600';
                tag.onclick = () => toggleMonth(month, tag);
                container.appendChild(tag);
            });
        }
        
        function toggleMonth(month, element) {
            const color = getMonthColor(month);
            if (selectedMonths.has(month)) {
                selectedMonths.delete(month);
                element.classList.remove('selected');
                element.style.backgroundColor = 'white';
                element.style.color = '#666';
                element.style.borderColor = '#ddd';
                element.style.fontWeight = 'normal';
            } else {
                selectedMonths.add(month);
                element.classList.add('selected');
                element.style.backgroundColor = color + '20';
                element.style.color = '#333';
                element.style.borderColor = color;
                element.style.fontWeight = '600';
            }
        }
        
        function selectAllMonths() {
            selectedMonths = new Set(availableMonths);
            document.querySelectorAll('.month-tag').forEach(tag => {
                const month = tag.textContent;
                const color = getMonthColor(month);
                tag.classList.add('selected');
                tag.style.backgroundColor = color + '20';
                tag.style.color = '#333';
                tag.style.borderColor = color;
                tag.style.fontWeight = '600';
            });
        }
        
        function clearAllMonths() {
            selectedMonths.clear();
            document.querySelectorAll('.month-tag').forEach(tag => {
                tag.classList.remove('selected');
                tag.style.backgroundColor = 'white';
                tag.style.color = '#666';
                tag.style.borderColor = '#ddd';
                tag.style.fontWeight = 'normal';
            });
        }
        
        function applyFilter() {
            if (selectedMonths.size === 0) {
                alert('Please select at least one month');
                return;
            }
            
            document.getElementById('loading').style.display = 'block';
            document.getElementById('loadingText').textContent = 'Preparing data...';
            document.getElementById('loadingDetail').textContent = 'Filtering locations by selected months';
            document.getElementById('map').innerHTML = '';
            
            // Filter locations
            const filteredLocations = allLocations.filter(loc => 
                selectedMonths.has(loc.month)
            );
            
            document.getElementById('loadingDetail').textContent = `Processing ${filteredLocations.length} locations...`;
            
            // Generate map
            fetch('/generate_filtered_map', {
                method: 'POST',
                headers: {
                    'Content-Type': 'application/json'
                },
                body: JSON.stringify({ 
                    locations: filteredLocations,
                    months: Array.from(selectedMonths)
                })
            })
            .then(response => {
                document.getElementById('loadingDetail').textContent = 'Rendering map with markers...';
                return response.json();
            })
            .then(data => {
                if (data.success) {
                    document.getElementById('loadingDetail').textContent = 'Finalizing map display...';
                    document.getElementById('map').innerHTML = data.html;
                    
                    // Store photo data globally
                    if (data.photoData) {
                        window.locationPhotos = data.photoData;
                    }
                    
                    setTimeout(() => {
                        document.getElementById('loading').style.display = 'none';
                    }, 300);
                } else {
                    alert('Error generating map: ' + data.error);
                    document.getElementById('loading').style.display = 'none';
                }
            })
            .catch(error => {
                alert('Error: ' + error.message);
                document.getElementById('loading').style.display = 'none';
            });
        }
        
        let currentPhotos = [];  // Store current photos for sorting and lightbox
        let currentLightboxIndex = 0;
        
        function getLastTwoFolders(path) {
            const parts = path.split('/').filter(p => p);
            if (parts.length >= 3) {
                return parts.slice(-3, -1).join('/');
            } else if (parts.length >= 2) {
                return parts.slice(-2, -1)[0];
            }
            return '';
        }
        
        function showPhotos(location, month, photos) {
            const panel = document.getElementById('photoPanel');
            const photoList = document.getElementById('photoList');
            
            console.log('showPhotos called:', location, month, photos);
            
            // Store photos globally for sorting and lightbox
            currentPhotos = photos.map((photoPath, index) => ({
                path: photoPath,
                fileName: photoPath.split('/').pop(),
                folderPath: getLastTwoFolders(photoPath),
                index: index
            }));
            
            // Update panel info
            document.getElementById('panelLocation').textContent = location;
            document.getElementById('panelMonth').textContent = month;
            document.getElementById('photoCountText').textContent = `${photos.length} photo${photos.length !== 1 ? 's' : ''}`;
            
            // Render photos
            renderPhotos();
            
            // Show panel
            panel.classList.add('show');
        }
        
        function renderPhotos() {
            const photoList = document.getElementById('photoList');
            photoList.innerHTML = '';
            
            if (currentPhotos.length === 0) {
                photoList.innerHTML = '<p style="text-align: center; color: #999; padding: 20px;">No photos available</p>';
                return;
            }
            
            currentPhotos.forEach((photo, index) => {
                const photoItem = document.createElement('div');
                photoItem.className = 'photo-item';
                
                const encodedPath = encodeURIComponent(photo.path.startsWith('/') ? photo.path : '/' + photo.path);
                
                const dateStr = extractDateFromFilename(photo.fileName);
                // Show folder path with filename for panel
                const displayName = photo.folderPath ? `${photo.folderPath}/${photo.fileName}` : photo.fileName;
                
                console.log('Photo:', photo.fileName, 'Folder:', photo.folderPath, 'Display:', displayName);
                
                photoItem.innerHTML = `
                    <img src="/photo/${encodedPath}" 
                         alt="${photo.fileName}" 
                         onclick="openLightbox(${index})"
                         onerror="this.parentElement.innerHTML='<div style=&quot;padding: 20px; text-align: center; color: #999;&quot;>Image not accessible<br><small>${photo.fileName}</small></div>'"
                         loading="lazy">
                    <div class="photo-info">${displayName}</div>
                    ${dateStr ? `<div class="photo-date">${dateStr}</div>` : ''}
                `;
                
                photoList.appendChild(photoItem);
            });
            
            // Update gallery view based on panel width
            updateGalleryView();
        }
        
        function extractDateFromFilename(fileName) {
            // Try to extract date from common photo filename patterns
            // IMG_YYYYMMDD, IMG_YYYY-MM-DD, etc.
            const patterns = [
                /IMG_(\d{4})(\d{2})(\d{2})/,  // IMG_20250101
                /(\d{4})-(\d{2})-(\d{2})/,     // 2025-01-01
                /(\d{4})_(\d{2})_(\d{2})/      // 2025_01_01
            ];
            
            for (const pattern of patterns) {
                const match = fileName.match(pattern);
                if (match) {
                    const year = match[1];
                    const month = match[2];
                    const day = match[3];
                    return `${year}-${month}-${day}`;
                }
            }
            
            return '';
        }
        
        function sortPhotos() {
            const sortValue = document.getElementById('sortSelect').value;
            
            if (sortValue === 'name') {
                currentPhotos.sort((a, b) => a.fileName.localeCompare(b.fileName));
            } else if (sortValue === 'date-asc' || sortValue === 'date-desc') {
                currentPhotos.sort((a, b) => {
                    const dateA = extractDateFromFilename(a.fileName);
                    const dateB = extractDateFromFilename(b.fileName);
                    
                    if (!dateA && !dateB) return 0;
                    if (!dateA) return 1;
                    if (!dateB) return -1;
                    
                    const comparison = dateA.localeCompare(dateB);
                    return sortValue === 'date-asc' ? comparison : -comparison;
                });
            }
            
            renderPhotos();
        }
        
        function updateGalleryView() {
            const panel = document.getElementById('photoPanel');
            const photoList = document.getElementById('photoList');
            const panelWidth = panel.offsetWidth;
            const windowWidth = window.innerWidth;
            const widthPercent = (panelWidth / windowWidth) * 100;
            
            // Remove all layout classes
            photoList.classList.remove('single-column', 'gallery-view-2', 'gallery-view-3');
            
            // Apply appropriate layout based on panel width
            if (widthPercent < 30) {
                photoList.classList.add('single-column');
            } else if (widthPercent >= 30 && widthPercent <= 40) {
                photoList.classList.add('gallery-view-2');
            } else {
                photoList.classList.add('gallery-view-3');
            }
        }
        
        function openLightbox(index) {
            currentLightboxIndex = index;
            const photo = currentPhotos[index];
            const encodedPath = encodeURIComponent(photo.path.startsWith('/') ? photo.path : '/' + photo.path);
            
            document.getElementById('lightboxImg').src = `/photo/${encodedPath}`;
            document.getElementById('lightboxTitle').textContent = photo.path;
            document.getElementById('lightboxInfo').textContent = `${index + 1} / ${currentPhotos.length}`;
            document.getElementById('lightbox').classList.add('show');
            
            // Prevent body scroll
            document.body.style.overflow = 'hidden';
        }
        
        function closeLightbox() {
            document.getElementById('lightbox').classList.remove('show');
            document.body.style.overflow = '';
        }
        
        function navigateLightbox(direction) {
            currentLightboxIndex += direction;
            
            // Wrap around
            if (currentLightboxIndex < 0) {
                currentLightboxIndex = currentPhotos.length - 1;
            } else if (currentLightboxIndex >= currentPhotos.length) {
                currentLightboxIndex = 0;
            }
            
            const photo = currentPhotos[currentLightboxIndex];
            const encodedPath = encodeURIComponent(photo.path.startsWith('/') ? photo.path : '/' + photo.path);
            
            document.getElementById('lightboxImg').src = `/photo/${encodedPath}`;
            document.getElementById('lightboxTitle').textContent = photo.fileName;
            document.getElementById('lightboxInfo').textContent = `${currentLightboxIndex + 1} / ${currentPhotos.length}`;
        }
        
        // Keyboard navigation for lightbox
        document.addEventListener('keydown', function(e) {
            const lightbox = document.getElementById('lightbox');
            if (lightbox.classList.contains('show')) {
                if (e.key === 'Escape') {
                    closeLightbox();
                } else if (e.key === 'ArrowLeft') {
                    navigateLightbox(-1);
                } else if (e.key === 'ArrowRight') {
                    navigateLightbox(1);
                }
            }
        });
        
        // Wrapper function to be called from iframe
        function showPhotosFromMap(locationName) {
            console.log('showPhotosFromMap called for:', locationName);
            const data = window.locationPhotos[locationName];
            if (data) {
                console.log('Found photo data:', data);
                showPhotos(locationName, data.month, data.photos);
            } else {
                console.error('No photo data found for location:', locationName);
            }
        }
        
        // Make functions available globally for iframe callbacks
        window.showPhotos = showPhotos;
        window.showPhotosFromMap = showPhotosFromMap;
        
        function closePhotoPanel() {
            const panel = document.getElementById('photoPanel');
            
            panel.classList.remove('show');
        }
        
        // Resize functionality
        (function() {
            const resizeHandle = document.getElementById('resizeHandle');
            const panel = document.getElementById('photoPanel');
            let isResizing = false;
            let startX = 0;
            let startWidth = 0;
            
            resizeHandle.addEventListener('mousedown', function(e) {
                isResizing = true;
                startX = e.clientX;
                startWidth = panel.offsetWidth;
                resizeHandle.classList.add('active');
                document.body.style.cursor = 'ew-resize';
                document.body.style.userSelect = 'none';
                e.preventDefault();
            });
            
            document.addEventListener('mousemove', function(e) {
                if (!isResizing) return;
                
                // Calculate delta - drag left increases width, drag right decreases
                const deltaX = startX - e.clientX;
                const newWidth = startWidth + deltaX;
                
                // Apply min/max constraints
                const minWidth = 300;
                const maxWidth = window.innerWidth * 0.9;
                const clampedWidth = Math.max(minWidth, Math.min(newWidth, maxWidth));
                
                panel.style.width = clampedWidth + 'px';
                
                // Update gallery view dynamically
                updateGalleryView();
            });
            
            document.addEventListener('mouseup', function() {
                if (isResizing) {
                    isResizing = false;
                    resizeHandle.classList.remove('active');
                    document.body.style.cursor = '';
                    document.body.style.userSelect = '';
                }
            });
        })();
    </script>
</body>
</html>'''
    
    with open(templates_dir / 'map_view.html', 'w') as f:
        f.write(map_view_html)
    
    # Create the HTML template
    html_content = '''<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Travel Location Extractor</title>
    <style>
        * {
            margin: 0;
            padding: 0;
            box-sizing: border-box;
        }
        
        body {
            font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Arial, sans-serif;
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            min-height: 100vh;
            padding: 20px;
        }
        
        .container {
            max-width: 800px;
            margin: 0 auto;
            background: white;
            border-radius: 12px;
            box-shadow: 0 10px 40px rgba(0,0,0,0.2);
            padding: 40px;
        }
        
        h1 {
            color: #333;
            margin-bottom: 10px;
            font-size: 2em;
        }
        
        .subtitle {
            color: #666;
            margin-bottom: 30px;
            font-size: 0.95em;
        }
        
        .form-group {
            margin-bottom: 20px;
        }
        
        label {
            display: block;
            margin-bottom: 8px;
            color: #444;
            font-weight: 500;
        }
        
        .checkbox-group {
            display: flex;
            align-items: center;
            gap: 8px;
            margin-bottom: 20px;
            padding: 12px;
            background: #f5f5f5;
            border-radius: 8px;
        }
        
        .checkbox-group input[type="checkbox"] {
            width: 18px;
            height: 18px;
            cursor: pointer;
        }
        
        .checkbox-group label {
            margin: 0;
            cursor: pointer;
            font-weight: normal;
        }
        
        textarea {
            width: 100%;
            padding: 12px;
            border: 2px solid #ddd;
            border-radius: 8px;
            font-family: monospace;
            font-size: 14px;
            resize: vertical;
            transition: border-color 0.3s;
        }
        
        textarea:focus {
            outline: none;
            border-color: #667eea;
        }
        
        .btn {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            border: none;
            padding: 14px 32px;
            border-radius: 8px;
            font-size: 16px;
            font-weight: 600;
            cursor: pointer;
            transition: transform 0.2s, box-shadow 0.2s;
            width: 100%;
        }
        
        .btn:hover:not(:disabled) {
            transform: translateY(-2px);
            box-shadow: 0 5px 20px rgba(102, 126, 234, 0.4);
        }
        
        .btn:disabled {
            opacity: 0.6;
            cursor: not-allowed;
        }
        
        .status {
            margin-top: 20px;
            padding: 15px;
            border-radius: 8px;
            display: none;
        }
        
        .status.info {
            background: #e3f2fd;
            color: #1565c0;
            border-left: 4px solid #1565c0;
        }
        
        .status.success {
            background: #e8f5e9;
            color: #2e7d32;
            border-left: 4px solid #2e7d32;
        }
        
        .status.error {
            background: #ffebee;
            color: #c62828;
            border-left: 4px solid #c62828;
        }
        
        .actions {
            margin-top: 20px;
            display: none;
            gap: 10px;
        }
        
        .actions.show {
            display: flex;
        }
        
        .btn-secondary {
            background: #4caf50;
            flex: 1;
        }
        
        .btn-secondary:hover {
            background: #45a049;
        }
        
        .btn-tertiary {
            background: #2196f3;
            flex: 1;
        }
        
        .btn-tertiary:hover {
            background: #0b7dda;
        }
        
        .filter-section {
            margin-top: 20px;
            padding: 20px;
            background: #f5f5f5;
            border-radius: 8px;
            display: none;
        }
        
        .filter-section.show {
            display: block;
        }
        
        .filter-title {
            font-weight: 600;
            margin-bottom: 10px;
            color: #333;
        }
        
        .month-filters {
            display: flex;
            flex-wrap: wrap;
            gap: 8px;
            margin-bottom: 15px;
        }
        
        .month-tag {
            padding: 6px 12px;
            background: white;
            border: 2px solid #ddd;
            border-radius: 20px;
            cursor: pointer;
            font-size: 0.85em;
            transition: all 0.2s;
        }
        
        .month-tag:hover {
            border-color: #667eea;
        }
        
        .month-tag.selected {
            /* Styles applied via JavaScript */
        }
        
        .filter-actions {
            display: flex;
            gap: 10px;
        }
        
        .btn-small {
            padding: 8px 16px;
            font-size: 0.85em;
            background: #666;
            color: white;
            border: none;
            border-radius: 6px;
            cursor: pointer;
        }
        
        .btn-small:hover {
            background: #555;
        }
        
        .spinner {
            border: 3px solid #f3f3f3;
            border-top: 3px solid #667eea;
            border-radius: 50%;
            width: 24px;
            height: 24px;
            animation: spin 1s linear infinite;
            display: inline-block;
            margin-right: 10px;
            vertical-align: middle;
        }
        
        @keyframes spin {
            0% { transform: rotate(0deg); }
            100% { transform: rotate(360deg); }
        }
        
        .help-text {
            color: #666;
            font-size: 0.85em;
            margin-top: 5px;
        }
    </style>
</head>
<body>
    <div class="container">
        <h1>🗺️ Travel Location Extractor</h1>
        <p class="subtitle">Extract GPS data from photos and visualize your travels on an interactive map</p>
        
        <div class="checkbox-group">
            <input type="checkbox" id="useExistingCsv" onchange="togglePathInput()">
            <label for="useExistingCsv">Use existing CSV (skip extraction)</label>
        </div>
        
        <div class="form-group" id="pathGroup">
            <label for="paths">Photo/Video Folder Paths</label>
            <textarea 
                id="paths" 
                rows="5" 
                placeholder="Enter folder paths (one per line)&#10;Example:&#10;/Volumes/SujaySSD/trips/2025/Trip1&#10;/Users/username/Pictures/Vacation"
            ></textarea>
            <p class="help-text">Enter one or more folder paths containing photos with GPS data</p>
        </div>
        
        <button class="btn" onclick="startExtraction()" id="extractBtn">
            Extract & Generate Map
        </button>
        
        <div id="status" class="status"></div>
        
        <div id="filterSection" class="filter-section">
            <div class="filter-title">🔍 Filter by Month</div>
            <div id="monthFilters" class="month-filters"></div>
            <div class="filter-actions">
                <button class="btn-small" onclick="selectAllMonths()">Select All</button>
                <button class="btn-small" onclick="clearAllMonths()">Clear All</button>
                <button class="btn btn-secondary" onclick="applyFilter()" style="flex: 1; margin: 0;">Apply Filter & View Map</button>
            </div>
        </div>
        
        <div id="actions" class="actions">
            <button class="btn btn-secondary" onclick="window.open('/map', '_blank')">
                🗺️ View Map
            </button>
            <button class="btn btn-tertiary" onclick="window.open('/csv', '_blank')">
                📥 Download CSV
            </button>
        </div>
    </div>
    
    <script>
        let statusCheckInterval;
        let allLocations = [];
        let availableMonths = [];
        let selectedMonths = new Set();
        
        function getMonthColor(month) {
            const monthName = month.split(' ')[0];
            const colors = {
                'January': '#2196f3', 'February': '#9c27b0', 'March': '#4caf50',
                'April': '#ff9800', 'May': '#f44336', 'June': '#e91e63',
                'July': '#03a9f4', 'August': '#8bc34a', 'September': '#f5deb3',
                'October': '#1565c0', 'November': '#c62828', 'December': '#2e7d32'
            };
            return colors[monthName] || '#999';
        }
        
        function sortMonths(months) {
            const monthOrder = {
                'January': 1, 'February': 2, 'March': 3, 'April': 4,
                'May': 5, 'June': 6, 'July': 7, 'August': 8,
                'September': 9, 'October': 10, 'November': 11, 'December': 12
            };
            
            return months.sort((a, b) => {
                const [monthA, yearA] = a.split(' ');
                const [monthB, yearB] = b.split(' ');
                
                // Sort by year descending, then by month descending
                if (yearA !== yearB) {
                    return yearB - yearA;
                }
                return monthOrder[monthB] - monthOrder[monthA];
            });
        }
        
        function togglePathInput() {
            const useExisting = document.getElementById('useExistingCsv').checked;
            const pathGroup = document.getElementById('pathGroup');
            const extractBtn = document.getElementById('extractBtn');
            
            if (useExisting) {
                pathGroup.style.display = 'none';
                extractBtn.textContent = 'Load Existing Data & View Map';
            } else {
                pathGroup.style.display = 'block';
                extractBtn.textContent = 'Extract & Generate Map';
            }
        }
        
        function startExtraction() {
            const useExisting = document.getElementById('useExistingCsv').checked;
            
            if (useExisting) {
                // Skip extraction, just load existing CSV
                document.getElementById('extractBtn').disabled = true;
                showStatus('info', '<span class="spinner"></span>Loading existing data...');
                
                loadLocations();
                return;
            }
            
            const paths = document.getElementById('paths').value
                .split('\\n')
                .map(p => p.trim())
                .filter(p => p.length > 0);
            
            if (paths.length === 0) {
                showStatus('error', 'Please enter at least one folder path');
                return;
            }
            
            document.getElementById('extractBtn').disabled = true;
            document.getElementById('actions').classList.remove('show');
            document.getElementById('filterSection').classList.remove('show');
            
            fetch('/extract', {
                method: 'POST',
                headers: {
                    'Content-Type': 'application/json'
                },
                body: JSON.stringify({ paths: paths })
            })
            .then(response => response.json())
            .then(data => {
                if (data.error) {
                    showStatus('error', data.error);
                    document.getElementById('extractBtn').disabled = false;
                } else {
                    showStatus('info', '<span class="spinner"></span>Processing started...');
                    startStatusCheck();
                }
            })
            .catch(error => {
                showStatus('error', 'Error: ' + error.message);
                document.getElementById('extractBtn').disabled = false;
            });
        }
        
        function startStatusCheck() {
            statusCheckInterval = setInterval(checkStatus, 1000);
        }
        
        function checkStatus() {
            fetch('/status')
                .then(response => response.json())
                .then(data => {
                    if (data.running) {
                        showStatus('info', '<span class="spinner"></span>' + data.progress);
                    } else if (data.complete) {
                        clearInterval(statusCheckInterval);
                        const duration = data.duration ? formatDuration(data.duration) : '';
                        const durationText = duration ? ` ⏱️ Total time: ${duration}` : '';
                        const completionMessage = data.progress + ' Map and CSV generated successfully!' + durationText;
                        showStatus('success', completionMessage);
                        document.getElementById('extractBtn').disabled = false;
                        loadLocations(completionMessage);
                    } else if (data.error) {
                        clearInterval(statusCheckInterval);
                        const duration = data.duration ? formatDuration(data.duration) : '';
                        const durationText = duration ? ` (failed after ${duration})` : '';
                        showStatus('error', '❌ Error: ' + data.error + durationText);
                        document.getElementById('extractBtn').disabled = false;
                    }
                });
        }
        
        function formatDuration(seconds) {
            if (seconds < 60) {
                return `${Math.round(seconds)}s`;
            } else if (seconds < 3600) {
                const mins = Math.floor(seconds / 60);
                const secs = Math.round(seconds % 60);
                return `${mins}m ${secs}s`;
            } else {
                const hours = Math.floor(seconds / 3600);
                const mins = Math.floor((seconds % 3600) / 60);
                return `${hours}h ${mins}m`;
            }
        }
        
        function loadLocations(completionMessage) {
            fetch('/locations')
                .then(response => response.json())
                .then(data => {
                    if (data.error) {
                        showStatus('error', data.error);
                        document.getElementById('extractBtn').disabled = false;
                        return;
                    }
                    
                    allLocations = data.locations;
                    availableMonths = sortMonths(data.months.slice());
                    selectedMonths = new Set(availableMonths);
                    
                    renderMonthFilters();
                    document.getElementById('filterSection').classList.add('show');
                    
                    // Keep the completion message with timing if provided, otherwise show default
                    if (completionMessage) {
                        showStatus('success', completionMessage);
                    } else {
                        showStatus('success', '✅ Data loaded successfully! Map ready.');
                    }
                    document.getElementById('extractBtn').disabled = false;
                    
                    // Show action buttons
                    const actionsDiv = document.getElementById('actions');
                    actionsDiv.innerHTML = `
                        <button class="btn btn-secondary" onclick="window.location.href='/map'">
                            🗺️ View Map
                        </button>
                        <button class="btn btn-tertiary" onclick="window.open('/csv', '_blank')">
                            📥 Download CSV
                        </button>
                    `;
                    actionsDiv.classList.add('show');
                })
                .catch(error => {
                    showStatus('error', 'Error loading data: ' + error.message + '. Please run extraction first.');
                    document.getElementById('extractBtn').disabled = false;
                });
        }
        
        function renderMonthFilters() {
            const container = document.getElementById('monthFilters');
            container.innerHTML = '';
            
            availableMonths.forEach(month => {
                const tag = document.createElement('div');
                tag.className = 'month-tag selected';
                tag.textContent = month;
                const color = getMonthColor(month);
                tag.style.backgroundColor = color + '20';
                tag.style.color = '#333';
                tag.style.borderColor = color;
                tag.style.fontWeight = '600';
                tag.onclick = () => toggleMonth(month, tag);
                container.appendChild(tag);
            });
        }
        
        function toggleMonth(month, element) {
            const color = getMonthColor(month);
            if (selectedMonths.has(month)) {
                selectedMonths.delete(month);
                element.classList.remove('selected');
                element.style.backgroundColor = 'white';
                element.style.color = '#666';
                element.style.borderColor = '#ddd';
                element.style.fontWeight = 'normal';
            } else {
                selectedMonths.add(month);
                element.classList.add('selected');
                element.style.backgroundColor = color + '20';
                element.style.color = '#333';
                element.style.borderColor = color;
                element.style.fontWeight = '600';
            }
        }
        
        function selectAllMonths() {
            selectedMonths = new Set(availableMonths);
            document.querySelectorAll('.month-tag').forEach(tag => {
                const month = tag.textContent;
                const color = getMonthColor(month);
                tag.classList.add('selected');
                tag.style.backgroundColor = color + '20';
                tag.style.color = '#333';
                tag.style.borderColor = color;
                tag.style.fontWeight = '600';
            });
        }
        
        function clearAllMonths() {
            selectedMonths.clear();
            document.querySelectorAll('.month-tag').forEach(tag => {
                tag.classList.remove('selected');
                tag.style.backgroundColor = 'white';
                tag.style.color = '#666';
                tag.style.borderColor = '#ddd';
                tag.style.fontWeight = 'normal';
            });
        }
        
        function applyFilter() {
            if (selectedMonths.size === 0) {
                showStatus('error', 'Please select at least one month');
                return;
            }
            
            // Filter locations by selected months
            const filteredLocations = allLocations.filter(loc => 
                selectedMonths.has(loc.month)
            );
            
            if (filteredLocations.length === 0) {
                showStatus('error', 'No locations found for selected months');
                return;
            }
            
            // Generate filtered map
            showStatus('info', '<span class="spinner"></span>Generating filtered map...');
            
            fetch('/generate_filtered_map', {
                method: 'POST',
                headers: {
                    'Content-Type': 'application/json'
                },
                body: JSON.stringify({ 
                    locations: filteredLocations,
                    months: Array.from(selectedMonths)
                })
            })
            .then(response => response.json())
            .then(data => {
                if (data.success) {
                    showStatus('success', '✅ Filtered map generated!');
                    window.open('/filtered_map', '_blank');
                } else {
                    showStatus('error', 'Error generating filtered map');
                }
            })
            .catch(error => {
                showStatus('error', 'Error: ' + error.message);
            });
        }
        
        function showStatus(type, message) {
            const statusDiv = document.getElementById('status');
            statusDiv.className = 'status ' + type;
            statusDiv.innerHTML = message;
            statusDiv.style.display = 'block';
        }
    </script>
</body>
</html>'''
    
    with open(templates_dir / 'index.html', 'w') as f:
        f.write(html_content)
    
    print("\n" + "="*60)
    print("Travel Location Extractor - Web Interface")
    print("="*60)
    print("\nStarting server...")
    print("Open your browser and go to: http://localhost:5001")
    print("\nPress Ctrl+C to stop the server\n")
    
    app.run(debug=False, host='0.0.0.0', port=5001)
