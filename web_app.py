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

# Determine the base directory for templates
if getattr(sys, 'frozen', False):
    # Running in a py2app bundle
    BASE_DIR = Path(os.getcwd())
else:
    # Running normally
    BASE_DIR = Path(__file__).parent

# Initialize Flask with explicit template and static paths
app = Flask(__name__,
            template_folder=str(BASE_DIR / 'templates'),
            static_folder=str(BASE_DIR / 'static') if (BASE_DIR / 'static').exists() else None)

# Global variable to track processing status
processing_status = {
    'running': False,
    'progress': '',
    'complete': False,
    'error': None,
    'start_time': None,
    'end_time': None,
    'duration': None,
    'files_scanned': 0,
    'total_files': 0,
    'current_step': ''
}


def get_unified_data_path():
    """Get path to unified data storage file."""
    return Path(__file__).parent / 'travel_data.json'


def load_unified_data():
    """Load data from unified storage, migrating from old format if needed."""
    data_file = get_unified_data_path()
    
    if not data_file.exists():
        # Try migration
        if migrate_to_unified_storage():
            return load_unified_data()
        
        # Return empty structure
        return {
            'version': '1.0',
            'metadata': {
                'created': None,
                'last_updated': None,
                'total_files': 0,
                'total_locations': 0
            },
            'cache': {},
            'locations': [],
            'user_preferences': {
                'filters': {
                    'selectedYears': [],
                    'selectedMonths': []
                },
                'map_config': {
                    'showMarkersAsDots': False,
                    'showRoute': False,
                    'routeOrder': 'chronological'
                }
            }
        }
    
    try:
        with open(data_file, 'r', encoding='utf-8') as f:
            return json.load(f)
    except Exception as e:
        print(f"Error loading unified data: {e}")
        return None


def save_unified_data(data):
    """Save data to unified storage."""
    import time
    data_file = get_unified_data_path()
    
    # Update metadata
    data['metadata']['last_updated'] = time.strftime('%Y-%m-%d %H:%M:%S')
    data['metadata']['total_files'] = len(data.get('cache', {}))
    data['metadata']['total_locations'] = len(data.get('locations', []))
    
    try:
        with open(data_file, 'w', encoding='utf-8') as f:
            json.dump(data, f, indent=2, ensure_ascii=False)
        return True
    except Exception as e:
        print(f"Error saving unified data: {e}")
        return False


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
    
    def file_progress_callback(scanned, total):
        """Callback to update file scanning progress."""
        processing_status['files_scanned'] = scanned
        processing_status['total_files'] = total
        processing_status['current_step'] = 'scanning'
    
    try:
        start_time = time.time()
        processing_status['running'] = True
        processing_status['complete'] = False
        processing_status['error'] = None
        processing_status['start_time'] = start_time
        processing_status['end_time'] = None
        processing_status['duration'] = None
        processing_status['files_scanned'] = 0
        processing_status['total_files'] = 0
        processing_status['current_step'] = 'starting'
        processing_status['progress'] = 'Starting extraction...'
        
        # Import the extraction functions
        sys.path.insert(0, str(Path(__file__).parent))
        from extract_travel_locations import process_media_files
        
        update_progress('📂 Scanning folders and reading files')
        
        # Process files with progress callback
        location_data = process_media_files(paths, progress_callback=file_progress_callback)
        
        if not location_data:
            processing_status['error'] = 'No location data found in any of the files.'
            processing_status['running'] = False
            return
        
        processing_status['current_step'] = 'writing'
        update_progress('💾 Saving to unified storage')
        
        # Load existing unified data or create new
        unified_data = load_unified_data()
        
        # Merge new location data with existing
        for month, clusters in location_data.items():
            for cluster_id, data in clusters.items():
                # Calculate average coordinates for this cluster
                coords = data['coords']
                avg_lat = sum(c[0] for c in coords) / len(coords)
                avg_lon = sum(c[1] for c in coords) / len(coords)
                
                # Check if this cluster already exists
                existing_cluster = None
                for loc in unified_data['locations']:
                    if (loc.get('month') == month and 
                        abs(loc.get('latitude', 0) - avg_lat) < 0.01 and
                        abs(loc.get('longitude', 0) - avg_lon) < 0.01):
                        existing_cluster = loc
                        break
                
                if existing_cluster:
                    # Merge with existing cluster
                    existing_photos = set(existing_cluster.get('photos', []))
                    for photo in data['photos']:
                        if photo not in existing_photos:
                            existing_cluster['photos'].append(photo)
                            existing_photos.add(photo)
                else:
                    # Add new cluster
                    unified_data['locations'].append({
                        'month': month,
                        'cluster_id': cluster_id,
                        'latitude': avg_lat,
                        'longitude': avg_lon,
                        'photos': data['photos']
                    })
        
        # Update metadata
        unified_data['metadata']['total_locations'] = len(unified_data['locations'])
        
        # Save unified data
        save_unified_data(unified_data)
        
        processing_status['current_step'] = 'mapping'
        update_progress('🗺️ Generating interactive map')
        
        # Generate map from unified storage
        from visualize_map import create_map
        
        # Convert unified data to format expected by create_map
        locations_for_map = []
        for loc in unified_data['locations']:
            folders = list(set(str(Path(photo).parent) for photo in loc.get('photos', [])))
            locations_for_map.append({
                'month': loc.get('month', 'Unknown'),
                'location': f"Cluster at ({loc['latitude']:.4f}, {loc['longitude']:.4f})",
                'latitude': loc['latitude'],
                'longitude': loc['longitude'],
                'folders': folders
            })
        
        map_file = Path(__file__).parent / 'travel_map.html'
        create_map(locations_for_map, str(map_file), radius_km=50)
        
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
    base_path = Path(__file__).parent
    unified_data_file = base_path / 'travel_data.json'
    
    # Check if unified data exists
    if not unified_data_file.exists():
        return "Map not yet generated. Please run extraction first.", 404
    
    return render_template('map_view.html')


@app.route('/locations')
def get_locations():
    """Get all clusters from unified storage."""
    # Load from unified storage
    data = load_unified_data()
    
    if not data or not data.get('locations'):
        return jsonify({'error': 'No location data available'}), 404
        
        if not data or not data.get('locations'):
            return jsonify({'error': 'Failed to load location data'}), 500
    
    photo_cache = data.get('cache', {})
    locations = []
    months = set()
    
    for loc_data in data.get('locations', []):
        lat = loc_data.get('latitude')
        lon = loc_data.get('longitude')
        
        if lat and lon:
            photos = loc_data.get('photos', [])
            
            # Enrich photos with cache metadata
            enriched_photos = []
            for photo_path in photos:
                photo_data = {'path': photo_path}
                if photo_path in photo_cache:
                    cached = photo_cache[photo_path]
                    photo_data['cluster_id'] = cached.get('cluster_id')
                    photo_data['lat'] = cached.get('lat')
                    photo_data['lon'] = cached.get('lon')
                    photo_data['date'] = cached.get('date')
                    photo_data['media_type'] = cached.get('media_type', 'photo')
                else:
                    photo_data['media_type'] = 'photo'
                enriched_photos.append(photo_data)
            
            cluster_id = loc_data.get('cluster_id', f'cluster_unknown')
            month = loc_data.get('month', 'Unknown')
            months.add(month)
            
            locations.append({
                'month': month,
                'cluster_id': cluster_id,
                'location': f"Cluster at ({lat:.4f}, {lon:.4f})",
                'latitude': lat,
                'longitude': lon,
                'folders': loc_data.get('folder_paths', []),
                'photo_count': len(enriched_photos),
                'photos': enriched_photos
            })
    
    return jsonify({
        'locations': locations,
        'months': sorted(list(months), key=lambda x: x.split()[-1] + x.split()[0])
    })


@app.route('/photo_metadata/<path:photo_path>', strict_slashes=False)
def get_photo_metadata(photo_path):
    """Get comprehensive EXIF metadata for a photo."""
    try:
        import urllib.parse
        
        # The Flask path converter removes the leading slash, so add it back
        decoded_path = '/' + urllib.parse.unquote(photo_path)
        
        print(f"[METADATA] Received path: {photo_path}")
        print(f"[METADATA] Decoded path: {decoded_path}")
        
        from pathlib import Path
        from lib.exif_handler import get_comprehensive_exif
        
        # Check if file exists
        file_path = Path(decoded_path)
        print(f"[METADATA] File exists: {file_path.exists()}")
        
        if not file_path.exists():
            return jsonify({'success': False, 'error': f'File not found: {decoded_path}'})
        
        metadata = get_comprehensive_exif(decoded_path)
        print(f"[METADATA] Metadata extracted: {metadata is not None}")
        
        if metadata:
            # Add file size to metadata
            file_size = file_path.stat().st_size
            # Format file size in human-readable format
            if file_size < 1024:
                size_str = f"{file_size} B"
            elif file_size < 1024 * 1024:
                size_str = f"{file_size / 1024:.2f} KB"
            elif file_size < 1024 * 1024 * 1024:
                size_str = f"{file_size / (1024 * 1024):.2f} MB"
            else:
                size_str = f"{file_size / (1024 * 1024 * 1024):.2f} GB"
            
            # Add file info to metadata
            if 'other' not in metadata:
                metadata['other'] = {}
            metadata['other']['File Size'] = size_str
            metadata['other']['File Path'] = decoded_path
            
            return jsonify({'success': True, 'metadata': metadata})
        else:
            return jsonify({'success': False, 'error': 'No metadata found in image'})
    except Exception as e:
        print(f"[METADATA] Error: {str(e)}")
        import traceback
        traceback.print_exc()
        return jsonify({'success': False, 'error': str(e)})


@app.route('/open_in_finder', methods=['POST'])
def open_in_finder():
    """Open a file in Finder (macOS) or file explorer."""
    try:
        import urllib.parse
        import subprocess
        import sys
        from pathlib import Path
        
        data = request.json
        file_path = data.get('file_path')
        
        if not file_path:
            return jsonify({'success': False, 'error': 'No file path provided'})
        
        # Ensure path is absolute
        if not file_path.startswith('/'):
            file_path = '/' + file_path
        
        file_path_obj = Path(file_path)
        
        if not file_path_obj.exists():
            return jsonify({'success': False, 'error': f'File not found: {file_path}'})
        
        print(f"[FINDER] Opening: {file_path}")
        
        # Open in Finder/Explorer based on OS
        if sys.platform == 'darwin':  # macOS
            subprocess.run(['open', '-R', file_path], check=True)
        elif sys.platform == 'win32':  # Windows
            subprocess.run(['explorer', '/select,', file_path], check=True)
        else:  # Linux
            # Open the parent directory
            subprocess.run(['xdg-open', str(file_path_obj.parent)], check=True)
        
        return jsonify({'success': True, 'message': 'File revealed in file manager'})
        
    except subprocess.CalledProcessError as e:
        return jsonify({'success': False, 'error': f'Failed to open file manager: {str(e)}'})
    except Exception as e:
        print(f"[FINDER] Error: {str(e)}")
        import traceback
        traceback.print_exc()
        return jsonify({'success': False, 'error': str(e)})


@app.route('/geocode_cluster', methods=['POST'])
def geocode_cluster():
    """Reverse geocode a cluster location and save it."""
    try:
        data = request.json
        cluster_id = data.get('cluster_id')
        lat = data.get('lat')
        lon = data.get('lon')
        month = data.get('month')
        
        if not all([cluster_id, lat, lon, month]):
            return jsonify({'success': False, 'error': 'Missing required parameters'})
        
        # Import geocoding function
        from lib.geocoding import get_location_from_coordinates, normalize_location
        from geopy.geocoders import Nominatim
        
        # Create geolocator
        geolocator = Nominatim(user_agent="year_recap_cluster_geocoder")
        
        # Get location name
        location_name = get_location_from_coordinates(lat, lon, geolocator)
        location_name = normalize_location(location_name)
        
        if not location_name:
            return jsonify({'success': False, 'error': 'Could not geocode location'})
        
        # Save to cache
        cache_file = Path(__file__).parent / '.extraction_cache.json'
        if cache_file.exists():
            from lib.cache import ExtractionCache
            cache = ExtractionCache(str(cache_file))
            
            # Update all files in this cluster with the location name
            for file_key, file_data in cache.cache.get('files', {}).items():
                cached_cluster = file_data.get('data', {}).get('cluster_id')
                if cached_cluster == cluster_id:
                    file_data['data']['location_name'] = location_name
            
            cache.save()
        
        # Update unified storage
        unified_data = load_unified_data()
        for loc in unified_data.get('locations', []):
            if (loc.get('cluster_id') == cluster_id and 
                loc.get('month') == month):
                loc['location_name'] = location_name
        
        save_unified_data(unified_data)
        
        return jsonify({'success': True, 'location': location_name})
        
    except Exception as e:
        import traceback
        traceback.print_exc()
        return jsonify({'success': False, 'error': str(e)})


@app.route('/photo/<path:photo_path>', strict_slashes=False)
def serve_photo(photo_path):
    """Serve a photo or video file with range request support."""
    try:
        # URL decode the path
        from urllib.parse import unquote
        decoded_path = unquote(photo_path)
        
        print(f"[PHOTO] Raw path: {photo_path}")
        print(f"[PHOTO] Decoded path: {decoded_path}")
        
        # Ensure absolute path starts with /
        if not decoded_path.startswith('/'):
            decoded_path = '/' + decoded_path
            
        print(f"[PHOTO] Final path: {decoded_path}")
        print(f"[PHOTO] File exists: {os.path.exists(decoded_path)}")
            
        if not os.path.exists(decoded_path) or not os.path.isfile(decoded_path):
            return f"Photo not found: {decoded_path}", 404
        
        # Check if it's a video file
        video_extensions = {'.mp4', '.mov', '.m4v', '.avi', '.mkv', '.wmv', '.flv', '.webm', '.3gp', '.mts'}
        file_ext = os.path.splitext(decoded_path)[1].lower()
        
        if file_ext in video_extensions:
            # Serve video with range request support for streaming
            mime_types = {
                '.mp4': 'video/mp4',
                '.mov': 'video/quicktime',
                '.m4v': 'video/x-m4v',
                '.avi': 'video/x-msvideo',
                '.mkv': 'video/x-matroska',
                '.wmv': 'video/x-ms-wmv',
                '.flv': 'video/x-flv',
                '.webm': 'video/webm',
                '.3gp': 'video/3gpp',
                '.mts': 'video/mp2t'
            }
            mimetype = mime_types.get(file_ext, 'video/mp4')
            
            # Get file size
            file_size = os.path.getsize(decoded_path)
            
            # Check for range request
            range_header = request.headers.get('Range', None)
            
            if range_header:
                # Parse range header
                byte_range = range_header.replace('bytes=', '').split('-')
                start = int(byte_range[0]) if byte_range[0] else 0
                end = int(byte_range[1]) if len(byte_range) > 1 and byte_range[1] else file_size - 1
                
                # Ensure end doesn't exceed file size
                end = min(end, file_size - 1)
                length = end - start + 1
                
                # Read the requested chunk
                with open(decoded_path, 'rb') as f:
                    f.seek(start)
                    data = f.read(length)
                
                # Create response with partial content
                response = app.response_class(
                    data,
                    206,  # Partial Content
                    mimetype=mimetype,
                    direct_passthrough=True
                )
                response.headers.add('Content-Range', f'bytes {start}-{end}/{file_size}')
                response.headers.add('Accept-Ranges', 'bytes')
                response.headers.add('Content-Length', str(length))
                return response
            else:
                # No range request, send entire file
                response = send_file(decoded_path, mimetype=mimetype)
                response.headers.add('Accept-Ranges', 'bytes')
                response.headers.add('Content-Length', str(file_size))
                return response
        
        # Check if it's a HEIC file that needs conversion
        elif decoded_path.lower().endswith(('.heic', '.heif')):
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


@app.route('/generate_filtered_map', methods=['POST'])
def generate_filtered_map():
    """Generate a map with filtered locations and return HTML."""
    try:
        data = request.json
        locations = data.get('locations', [])
        selected_months = data.get('months', [])
        
        print(f"[FILTERED_MAP] Received {len(locations)} locations")
        print(f"[FILTERED_MAP] Selected months: {selected_months}")
        
        if not locations:
            print("[FILTERED_MAP] ERROR: No locations provided")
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
        
        # Build JavaScript data for photos with unique IDs
        photo_data_js = {}
        marker_index = 0
        for (lat, lon), loc_list in coord_data.items():
            location_name = loc_list[0]['location']
            cluster_id = loc_list[0].get('cluster_id', f'cluster_unknown_{marker_index}')
            all_photos = []
            for loc in loc_list:
                all_photos.extend(loc.get('photos', []))
            
            # Create unique marker ID using coordinates
            marker_id = f"marker_{lat}_{lon}"
            photo_data_js[marker_id] = {
                'photos': all_photos,
                'month': ', '.join(sorted(set(loc['month'] for loc in loc_list))),
                'location': location_name,
                'cluster_id': cluster_id,
                'lat': lat,
                'lon': lon
            }
            marker_index += 1
        
        import json
        photo_data_json = json.dumps(photo_data_js)
        
        # Add markers
        for (lat, lon), loc_list in coord_data.items():
            months = set(loc['month'] for loc in loc_list)
            cluster_display = loc_list[0].get('location', f"Location at ({lat:.4f}, {lon:.4f})")
            
            # Count photos and videos separately
            all_photos = []
            for loc in loc_list:
                all_photos.extend(loc.get('photos', []))
            
            total_photos = sum(1 for p in all_photos if p.get('media_type', 'photo') == 'photo')
            total_videos = sum(1 for p in all_photos if p.get('media_type', 'photo') == 'video')
            
            first_month = sorted(months)[0]
            month_name = first_month.split()[0]
            color = month_colors.get(month_name, 'gray')
            
            # Create unique marker ID using coordinates
            marker_id = f"marker_{lat}_{lon}"
            
            # Build media count display
            media_parts = []
            if total_photos > 0:
                photo_text = "photos" if total_photos != 1 else "photo"
                media_parts.append(f'<span style="font-size: 20px;">📸</span> <span style="font-weight: bold;">{total_photos}</span> <span style="color: #666;">{photo_text}</span>')
            if total_videos > 0:
                video_text = "videos" if total_videos != 1 else "video"
                media_parts.append(f'<span style="font-size: 20px;">🎥</span> <span style="font-weight: bold;">{total_videos}</span> <span style="color: #666;">{video_text}</span>')
            
            media_count_html = '<br>'.join(media_parts) if media_parts else '<span style="color: #999;">No media</span>'
            
            popup_html = f"""
            <div style="font-family: Arial; font-size: 12px; min-width: 200px;">
                <h4 style="margin: 0 0 10px 0;">📍 {cluster_display}</h4>
                <b>Visited in:</b><br>
                {'<br>'.join(sorted(months))}<br><br>
                <div style="font-size: 14px; margin: 10px 0;">
                    {media_count_html}
                </div>
            </div>
            """
            
            # Get cluster_id for this marker
            cluster_id = loc_list[0].get('cluster_id', f'cluster_unknown_{marker_index}')
            
            # Add marker with custom icon showing media count and onclick handler
            total_media = total_photos + total_videos
            icon_html = f"""
            <div onclick="(window.parent.handleMarkerClick || window.top.handleMarkerClick)('{marker_id}')" 
                 style="position: relative; text-align: center; width: 40px; height: 50px; cursor: pointer;">
                <div style="position: absolute; top: 0; left: 50%; transform: translateX(-50%);
                            width: 35px; height: 35px; border-radius: 50% 50% 50% 0;
                            background: {color}; transform: translateX(-50%) rotate(-45deg);
                            box-shadow: 0 3px 6px rgba(0,0,0,0.4); border: 2px solid white;">
                </div>
                <i class="fa fa-camera" style="position: absolute; top: 8px; left: 50%; transform: translateX(-50%);
                                              font-size: 18px; color: white; z-index: 1; pointer-events: none;"></i>
                <div style="position: absolute; top: 38px; left: 50%; transform: translateX(-50%); 
                            background: white; color: {color}; font-weight: bold; font-size: 11px;
                            padding: 2px 6px; border-radius: 10px; border: 2px solid {color};
                            white-space: nowrap; box-shadow: 0 2px 4px rgba(0,0,0,0.3); z-index: 2; pointer-events: none;">
                    {total_media}
                </div>
            </div>
            """
            
            folium.Marker(
                location=[lat, lon],
                popup=folium.Popup(popup_html, max_width=300),
                tooltip=cluster_display,
                icon=folium.DivIcon(html=icon_html, icon_size=(40, 60), icon_anchor=(20, 50))
            ).add_to(m)
        
        # Return map HTML directly with photo data
        map_html = m._repr_html_()
        
        # Inject photo data, click handler, and zoom-based marker styling
        enhanced_html = f"""
        <style>
        /* Dot style for markers */
        .marker-dot {{
            width: 12px !important;
            height: 12px !important;
            border-radius: 50% !important;
            margin-left: -6px !important;
            margin-top: -6px !important;
            padding: 0 !important;
            border: 2px solid white !important;
            box-shadow: 0 2px 5px rgba(0,0,0,0.4) !important;
            overflow: hidden !important;
        }}
        .marker-dot > * {{
            display: none !important;
        }}
        /* Keep the background color when in dot mode */
        .marker-dot > div:first-child {{
            display: block !important;
            width: 100% !important;
            height: 100% !important;
            border-radius: 50% !important;
            transform: none !important;
            position: static !important;
            border: none !important;
        }}
        </style>
        <script>
        // Store photo data indexed by marker ID - expose to parent window
        (function() {{
            const photoData = {photo_data_json};
            
            // Try to access parent window
            try {{
                if (window.parent && window.parent !== window) {{
                    // We're in an iframe, store data in parent
                    if (!window.parent.locationPhotos) {{
                        window.parent.locationPhotos = {{}};
                    }}
                    Object.assign(window.parent.locationPhotos, photoData);
                    console.log('Photo data stored in parent window');
                }} else {{
                    // We're in the main window
                    if (!window.locationPhotos) {{
                        window.locationPhotos = {{}};
                    }}
                    Object.assign(window.locationPhotos, photoData);
                }}
            }} catch (e) {{
                console.error('Error storing photo data:', e);
                // Fallback to current window
                if (!window.locationPhotos) {{
                    window.locationPhotos = {{}};
                }}
                Object.assign(window.locationPhotos, photoData);
            }}
        }})();
        
        window.showPhotosCallback = function(location) {{
            const data = window.locationPhotos[location];
            if (data && window.parent && window.parent.showPhotos) {{
                window.parent.showPhotos(location, data.month, data.photos);
            }}
        }};
        
        // Function to get Leaflet map instance
        function getLeafletMap() {{
            // Try multiple methods to find the map
            if (typeof L !== 'undefined') {{
                // Method 1: Check for map in global scope
                for (let key in window) {{
                    if (window[key] instanceof L.Map) {{
                        return window[key];
                    }}
                }}
                
                // Method 2: Find map from container
                const mapDiv = document.querySelector('.folium-map');
                if (mapDiv && mapDiv._leaflet_id) {{
                    const mapId = mapDiv._leaflet_id;
                    for (let key in window) {{
                        if (window[key] instanceof L.Map && window[key]._container === mapDiv) {{
                            return window[key];
                        }}
                    }}
                }}
            }}
            return null;
        }}
        
        // Function to update marker styles based on zoom
        function updateMarkerStyles() {{
            const map = getLeafletMap();
            if (!map) return;
            
            const zoom = map.getZoom();
            const markers = document.querySelectorAll('.leaflet-marker-icon');
            
            markers.forEach(marker => {{
                if (zoom < 9) {{
                    marker.classList.add('marker-dot');
                }} else {{
                    marker.classList.remove('marker-dot');
                }}
            }});
        }}
        
        // Initialize zoom listener
        function initZoomListener() {{
            const map = getLeafletMap();
            if (map) {{
                map.on('zoomend', updateMarkerStyles);
                map.on('load', updateMarkerStyles);
                updateMarkerStyles();
                console.log('Zoom listener initialized, current zoom:', map.getZoom());
            }} else {{
                setTimeout(initZoomListener, 200);
            }}
        }}
        
        // Start initialization
        if (document.readyState === 'loading') {{
            document.addEventListener('DOMContentLoaded', initZoomListener);
        }} else {{
            setTimeout(initZoomListener, 100);
        }}
        </script>
        {map_html}
        """
        
        return jsonify({'success': True, 'html': enhanced_html, 'photoData': photo_data_js})
        
    except Exception as e:
        return jsonify({'error': str(e)}), 500


@app.route('/clear_cache', methods=['POST'])
def clear_cache():
    """Clear all data including the unified storage file."""
    try:
        base_path = Path(__file__).parent
        files_to_clear = [
            base_path / 'travel_data.json',  # Unified storage
            base_path / '.extraction_cache.json',  # EXIF cache
            base_path / 'travel_map.html',
            base_path / 'filtered_map.html'
        ]
        
        cleared_files = []
        for file_path in files_to_clear:
            if file_path.exists():
                file_path.unlink()
                cleared_files.append(file_path.name)
                print(f"✓ Deleted: {file_path.name}")
        
        if cleared_files:
            return jsonify({
                'success': True, 
                'message': f'All data cleared successfully. Deleted: {", ".join(cleared_files)}',
                'files': cleared_files
            })
        else:
            return jsonify({
                'success': True,
                'message': 'No data files found to clear'
            })
            
    except Exception as e:
        print(f"✗ Error clearing cache: {e}")
        return jsonify({'success': False, 'error': str(e)}), 500


@app.route('/export_data', methods=['GET'])
def export_data():
    """Export all travel data as a single JSON file."""
    try:
        base_path = Path(__file__).parent
        data_file = base_path / 'travel_data.json'
        
        if not data_file.exists():
            # Try to migrate from old format
            migrate_to_unified_storage()
        
        if data_file.exists():
            # Generate filename with timestamp
            from datetime import datetime
            timestamp = datetime.now().strftime('%Y-%m-%d')
            return send_file(
                str(data_file),
                mimetype='application/json',
                as_attachment=True,
                download_name=f'travel_data_{timestamp}.json'
            )
        else:
            return jsonify({
                'success': False,
                'error': 'No data available to export. Please extract locations first.'
            }), 404
            
    except Exception as e:
        print(f"✗ Error exporting data: {e}")
        return jsonify({'success': False, 'error': str(e)}), 500


@app.route('/import_data', methods=['POST'])
def import_data():
    """Import travel data from uploaded JSON file."""
    try:
        if 'file' not in request.files:
            return jsonify({'success': False, 'error': 'No file uploaded'}), 400
        
        file = request.files['file']
        
        if file.filename == '':
            return jsonify({'success': False, 'error': 'No file selected'}), 400
        
        if not file.filename.endswith('.json'):
            return jsonify({'success': False, 'error': 'File must be a JSON file'}), 400
        
        # Read and validate JSON
        try:
            data = json.load(file)
        except json.JSONDecodeError as e:
            return jsonify({'success': False, 'error': f'Invalid JSON file: {str(e)}'}), 400
        
        # Validate structure
        required_keys = ['version', 'metadata', 'cache', 'locations']
        if not all(key in data for key in required_keys):
            return jsonify({
                'success': False, 
                'error': 'Invalid data structure. Missing required keys.'
            }), 400
        
        # Save to unified storage
        base_path = Path(__file__).parent
        data_file = base_path / 'travel_data.json'
        
        with open(data_file, 'w', encoding='utf-8') as f:
            json.dump(data, f, indent=2, ensure_ascii=False)
        
        print(f"✓ Data imported successfully from {file.filename}")
        
        # Get stats
        cache_count = len(data.get('cache', {}))
        locations_count = len(data.get('locations', []))
        
        # Generate map from imported data
        try:
            from visualize_map import create_map
            
            # Create location list in the format expected by create_map
            locations_for_map = []
            for loc in data.get('locations', []):
                if loc.get('latitude') and loc.get('longitude'):
                    # Extract unique folder paths from photos
                    folders = list(set(
                        str(Path(photo).parent) for photo in loc.get('photos', [])
                    ))
                    
                    locations_for_map.append({
                        'month': loc.get('month', 'Unknown'),
                        'location': f"Cluster at ({loc['latitude']:.4f}, {loc['longitude']:.4f})",
                        'latitude': loc['latitude'],
                        'longitude': loc['longitude'],
                        'folders': folders  # create_map expects 'folders' not 'photos'
                    })
            
            if locations_for_map:
                map_file = base_path / 'travel_map.html'
                create_map(locations_for_map, str(map_file))
                print(f"✓ Map generated with {len(locations_for_map)} locations")
        except Exception as e:
            print(f"Warning: Could not generate map: {e}")
            import traceback
            traceback.print_exc()
        
        return jsonify({
            'success': True,
            'message': f'Data imported successfully! {cache_count} cached files, {locations_count} locations.',
            'stats': {
                'cached_files': cache_count,
                'locations': locations_count
            }
        })
            
    except Exception as e:
        print(f"✗ Error importing data: {e}")
        return jsonify({'success': False, 'error': str(e)}), 500


def migrate_to_unified_storage():
    """Migrate from old separate files to unified storage."""
    try:
        base_path = Path(__file__).parent
        data = {
            'version': '1.0',
            'metadata': {
                'created': None,
                'last_updated': None,
                'total_files': 0,
                'total_locations': 0
            },
            'cache': {},
            'locations': [],
            'user_preferences': {
                'filters': {
                    'selectedYears': [],
                    'selectedMonths': []
                },
                'map_config': {
                    'showMarkersAsDots': False,
                    'showRoute': False,
                    'routeOrder': 'chronological'
                }
            }
        }
        
        # Load cache
        cache_file = base_path / '.extraction_cache.json'
        if cache_file.exists():
            with open(cache_file, 'r', encoding='utf-8') as f:
                old_cache = json.load(f)
                data['cache'] = old_cache.get('files', {})
        
        # Load locations from CSV
        csv_file = base_path / 'travel_locations.csv'
        if csv_file.exists():
            import csv
            with open(csv_file, 'r', encoding='utf-8') as f:
                reader = csv.DictReader(f)
                for row in reader:
                    photos = row.get('photos', '').split('\n') if row.get('photos') else []
                    data['locations'].append({
                        'month': row.get('month', ''),
                        'cluster_id': row.get('cluster_id', row.get('location', '')),
                        'latitude': float(row['latitude']) if row.get('latitude') else None,
                        'longitude': float(row['longitude']) if row.get('longitude') else None,
                        'photos': [p.strip() for p in photos if p.strip()]
                    })
        
        # Update metadata
        import time
        data['metadata']['last_updated'] = time.strftime('%Y-%m-%d %H:%M:%S')
        data['metadata']['total_files'] = len(data['cache'])
        data['metadata']['total_locations'] = len(data['locations'])
        
        # Save unified file
        unified_file = base_path / 'travel_data.json'
        with open(unified_file, 'w', encoding='utf-8') as f:
            json.dump(data, f, indent=2, ensure_ascii=False)
        
        print(f"✓ Migrated to unified storage: {len(data['cache'])} files, {len(data['locations'])} locations")
        return True
        
    except Exception as e:
        print(f"✗ Migration failed: {e}")
        return False


@app.route('/save_preferences', methods=['POST'])
def save_preferences():
    """Save user preferences to unified storage."""
    try:
        prefs = request.json
        
        # Load unified data
        data = load_unified_data()
        
        # Ensure user_preferences exists
        if 'user_preferences' not in data:
            data['user_preferences'] = {
                'filters': {},
                'map_config': {}
            }
        
        # Update preferences
        if 'filters' in prefs:
            data['user_preferences']['filters'] = prefs['filters']
        
        if 'map_config' in prefs:
            data['user_preferences']['map_config'] = prefs['map_config']
        
        # Save
        save_unified_data(data)
        
        return jsonify({'success': True})
        
    except Exception as e:
        print(f"Error saving preferences: {e}")
        return jsonify({'success': False, 'error': str(e)}), 500


@app.route('/get_preferences', methods=['GET'])
def get_preferences():
    """Get user preferences from unified storage."""
    try:
        data = load_unified_data()
        
        # Return preferences or defaults
        prefs = data.get('user_preferences', {
            'filters': {
                'selectedYears': [],
                'selectedMonths': []
            },
            'map_config': {
                'showMarkersAsDots': False,
                'showRoute': False,
                'routeOrder': 'chronological'
            }
        })
        
        return jsonify(prefs)
        
    except Exception as e:
        print(f"Error loading preferences: {e}")
        return jsonify({
            'filters': {
                'selectedYears': [],
                'selectedMonths': []
            },
            'map_config': {
                'showMarkersAsDots': False,
                'showRoute': False,
                'routeOrder': 'chronological'
            }
        })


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
    map_view_html = r'''<!DOCTYPE html>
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
            display: flex;
            justify-content: space-between;
            align-items: center;
        }
        
        .header h1 {
            font-size: 1.5em;
            margin: 0;
        }
        
        .header .btn-back {
            padding: 8px 16px;
            font-size: 0.9em;
        }
        
        .hamburger-menu {
            background: rgba(255, 255, 255, 0.2);
            border: none;
            color: white;
            width: 40px;
            height: 40px;
            border-radius: 8px;
            cursor: pointer;
            display: flex;
            flex-direction: column;
            justify-content: center;
            align-items: center;
            gap: 5px;
            transition: all 0.3s;
        }
        
        .hamburger-menu:hover {
            background: rgba(255, 255, 255, 0.3);
        }
        
        .hamburger-menu span {
            display: block;
            width: 22px;
            height: 2px;
            background: white;
            border-radius: 2px;
            transition: all 0.3s;
        }
        
        .hamburger-menu.active span:nth-child(1) {
            transform: rotate(45deg) translate(6px, 6px);
        }
        
        .hamburger-menu.active span:nth-child(2) {
            opacity: 0;
        }
        
        .hamburger-menu.active span:nth-child(3) {
            transform: rotate(-45deg) translate(6px, -6px);
        }
        
        .filter-bar {
            display: none; /* Hidden - content moved to filter panel */
        }
        
        .filter-panel {
            position: fixed;
            top: 0;
            right: -450px;
            width: 450px;
            max-width: 90vw;
            height: 100vh;
            background: white;
            box-shadow: -4px 0 20px rgba(0,0,0,0.2);
            z-index: 10000;
            display: flex;
            flex-direction: column;
            transition: right 0.3s ease;
        }
        
        .filter-panel.show {
            right: 0;
        }
        
        .filter-panel-header {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            padding: 20px;
            display: flex;
            justify-content: space-between;
            align-items: center;
        }
        
        .filter-panel-header h2 {
            margin: 0;
            font-size: 1.3em;
        }
        
        .close-filter-panel {
            background: rgba(255, 255, 255, 0.2);
            border: none;
            color: white;
            width: 35px;
            height: 35px;
            border-radius: 50%;
            cursor: pointer;
            font-size: 24px;
            line-height: 1;
            transition: background 0.2s;
        }
        
        .close-filter-panel:hover {
            background: rgba(255, 255, 255, 0.3);
        }
        
        .filter-panel-content {
            flex: 1;
            overflow-y: auto;
            padding: 20px;
        }
        
        .filter-group {
            margin-bottom: 25px;
        }
        
        .filter-group-title {
            font-weight: 700;
            color: #333;
            margin-bottom: 12px;
            font-size: 1.05em;
            display: flex;
            align-items: center;
            gap: 8px;
        }
        
        .filter-group-actions {
            display: flex;
            gap: 8px;
            margin-bottom: 10px;
        }
        
        .checkbox-toggle {
            display: flex;
            align-items: center;
            gap: 10px;
            padding: 12px;
            background: #f9f9f9;
            border-radius: 8px;
            cursor: pointer;
            transition: background 0.2s;
        }
        
        .checkbox-toggle:hover {
            background: #f0f0f0;
        }
        
        .checkbox-toggle input[type="checkbox"] {
            width: 20px;
            height: 20px;
            cursor: pointer;
            accent-color: #667eea;
        }
        
        .checkbox-toggle label {
            flex: 1;
            cursor: pointer;
            font-size: 0.95em;
            color: #333;
            user-select: none;
        }
        
        .filter-overlay {
            position: fixed;
            top: 0;
            left: 0;
            right: 0;
            bottom: 0;
            background: rgba(0, 0, 0, 0.5);
            z-index: 9999;
            display: none;
            transition: opacity 0.3s;
        }
        
        .filter-overlay.show {
            display: block;
        }
        
        .year-filters, .month-filters {
            display: flex;
            flex-wrap: wrap;
            gap: 8px;
        }
        
        .year-tag, .month-tag {
            padding: 6px 12px;
            background: white;
            border: 2px solid #ddd;
            border-radius: 20px;
            cursor: pointer;
            font-size: 0.85em;
            transition: all 0.2s;
        }
        
        .year-tag:hover, .month-tag:hover {
            border-color: #667eea;
        }
        
        .year-tag.selected {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            border-color: #667eea;
            font-weight: 600;
        }
        
        .month-tag.selected {
            /* Styles applied via JavaScript */
        }
        
        .filter-actions {
            margin-top: 30px;
        }
        
        .btn-small {
            padding: 10px 18px;
            font-size: 0.9em;
            background: #666;
            color: white;
            border: none;
            border-radius: 6px;
            cursor: pointer;
            transition: background 0.2s;
            font-weight: 500;
        }
        
        .btn-small:hover {
            background: #555;
        }
        
        .btn-apply {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            padding: 12px 18px;
            font-size: 1em;
            font-weight: 600;
        }
        
        .btn-apply:hover {
            background: linear-gradient(135deg, #5568d3 0%, #653a8b 100%);
        }
        
        .btn-back {
            background: #2196f3;
            text-decoration: none;
            display: inline-block;
            color: white;
            padding: 12px 18px;
            border-radius: 6px;
            font-size: 1em;
            text-align: center;
            font-weight: 500;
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
        
        .photo-item video {
            width: 100%;
            height: auto;
            display: block;
            cursor: pointer;
            background: #000;
        }
        
        .photo-item video:hover {
            opacity: 0.95;
        }
        
        .photo-info {
            padding: 10px;
            padding-bottom: 5px;
            font-size: 0.85em;
            color: #666;
            word-break: break-all;
        }
        
        .photo-date {
            padding: 0 10px 5px 10px;
            font-size: 0.8em;
            color: #999;
            font-style: italic;
        }
        
        .photo-location {
            padding: 0 10px 5px 10px;
            font-size: 0.85em;
            color: #2196F3;
            font-weight: 500;
        }
        
        .photo-coords {
            padding: 0 10px 10px 10px;
            font-size: 0.75em;
            color: #888;
            font-family: monospace;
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
        
        /* Dot style for markers - parent page CSS */
        .leaflet-marker-icon.marker-dot {
            width: 12px !important;
            height: 12px !important;
            border-radius: 50% !important;
            margin-left: -6px !important;
            margin-top: -6px !important;
            padding: 0 !important;
            border: 2px solid white !important;
            box-shadow: 0 2px 5px rgba(0,0,0,0.4) !important;
            overflow: hidden !important;
        }
        .leaflet-marker-icon.marker-dot > * {
            display: none !important;
        }
        /* Keep the background color when in dot mode */
        .leaflet-marker-icon.marker-dot > div:first-child {
            display: block !important;
            width: 100% !important;
            height: 100% !important;
            border-radius: 50% !important;
            transform: none !important;
            position: static !important;
            border: none !important;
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
        }
        
        .lightbox.show {
            display: flex;
        }
        
        .lightbox-container {
            display: flex;
            width: 100%;
            height: 100%;
        }
        
        .lightbox-content {
            flex: 1;
            display: flex;
            align-items: center;
            justify-content: center;
            padding: 60px 20px 60px 20px;
        }
        
        .lightbox-content img {
            max-width: 100%;
            max-height: 100%;
            object-fit: contain;
        }
        
        .lightbox-metadata {
            width: 350px;
            background: rgba(20,20,20,0.95);
            color: white;
            overflow-y: auto;
            padding: 80px 20px 20px 20px;
            border-left: 1px solid rgba(255,255,255,0.1);
        }
        
        .lightbox-metadata h3 {
            font-size: 0.9em;
            color: #667eea;
            margin: 20px 0 10px 0;
            padding-bottom: 5px;
            border-bottom: 1px solid rgba(255,255,255,0.1);
            text-transform: uppercase;
            letter-spacing: 1px;
        }
        
        .lightbox-metadata h3:first-child {
            margin-top: 0;
        }
        
        .metadata-item {
            display: flex;
            justify-content: space-between;
            padding: 6px 0;
            font-size: 0.85em;
            border-bottom: 1px solid rgba(255,255,255,0.05);
        }
        
        .metadata-label {
            color: #999;
            margin-right: 10px;
            flex-shrink: 0;
        }
        
        .metadata-value {
            color: white;
            text-align: right;
            word-break: break-word;
        }
        
        .metadata-loading {
            text-align: center;
            padding: 40px 20px;
            color: #999;
        }
        
        .metadata-error {
            text-align: center;
            padding: 20px;
            color: #f44336;
            font-size: 0.85em;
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
            background: rgba(255,255,255,0.2);
            border: none;
            color: white;
            width: 40px;
            height: 40px;
            border-radius: 50%;
            cursor: pointer;
            font-size: 20px;
            line-height: 1;
            transition: background 0.2s;
        }
        
        .lightbox-nav:hover {
            background: rgba(255,255,255,0.3);
        }
        
        .lightbox-nav.prev {
            margin-right: 10px;
        }
        
        .lightbox-nav.next {
            margin-left: 10px;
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
            display: flex;
            align-items: center;
            gap: 15px;
        }
        
        .lightbox-header {
            position: absolute;
            top: 20px;
            left: 50%;
            transform: translateX(-50%);
            display: flex;
            flex-direction: column;
            align-items: center;
            gap: 10px;
            z-index: 10001;
            max-width: 90%;
        }
        
        .lightbox-title {
            background: rgba(0,0,0,0.7);
            color: white;
            padding: 10px 20px;
            border-radius: 20px;
            font-size: 0.9em;
            max-width: 100%;
            text-align: center;
            word-break: break-all;
        }
        
        .open-in-finder-btn {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            border: none;
            padding: 8px 16px;
            border-radius: 20px;
            font-size: 0.85em;
            cursor: pointer;
            transition: all 0.3s;
            box-shadow: 0 2px 8px rgba(0,0,0,0.3);
            white-space: nowrap;
        }
        
        .open-in-finder-btn:hover {
            transform: translateY(-2px);
            box-shadow: 0 4px 12px rgba(0,0,0,0.4);
            background: linear-gradient(135deg, #764ba2 0%, #667eea 100%);
        }
        
        .open-in-finder-btn:active {
            transform: translateY(0);
            box-shadow: 0 2px 6px rgba(0,0,0,0.3);
        }
        
        /* Responsive styles */
        @media (max-width: 768px) {
            .filter-panel {
                width: 100%;
                max-width: 100%;
                right: -100%;
            }
            
            .hamburger-menu {
                width: 35px;
                height: 35px;
            }
            
            .hamburger-menu span {
                width: 20px;
            }
            
            .filter-panel-header h2 {
                font-size: 1.1em;
            }
            
            .year-tag, .month-tag {
                font-size: 0.8em;
                padding: 5px 10px;
            }
        }
    </style>
</head>
<body>
    <div class="header">
        <a href="/" class="btn-back" style="margin-right: 15px;">← Back</a>
        <h1 style="flex: 1;">🗺️ Travel Map View</h1>
        <button class="hamburger-menu" onclick="toggleFilterPanel()">
            <span></span>
            <span></span>
            <span></span>
        </button>
    </div>
    
    <!-- Filter Overlay -->
    <div class="filter-overlay" id="filterOverlay" onclick="toggleFilterPanel()"></div>
    
    <!-- Filter Panel (Slide-out from right) -->
    <div class="filter-panel" id="filterPanel">
        <div class="filter-panel-header">
            <h2>🔍 Filters</h2>
            <button class="close-filter-panel" onclick="toggleFilterPanel()">×</button>
        </div>
        <div class="filter-panel-content">
            <!-- Year Filter -->
            <div class="filter-group">
                <div class="filter-group-title">📅 Year</div>
                <div class="filter-group-actions">
                    <button class="btn-small" onclick="selectAllYears()">Select All</button>
                    <button class="btn-small" onclick="clearAllYears()">Clear All</button>
                </div>
                <div class="year-filters" id="yearFilters"></div>
            </div>
            
            <!-- Month Filter -->
            <div class="filter-group">
                <div class="filter-group-title">📆 Month</div>
                <div class="filter-group-actions">
                    <button class="btn-small" onclick="selectAllMonths()">Select All</button>
                    <button class="btn-small" onclick="clearAllMonths()">Clear All</button>
                </div>
                <div class="month-filters" id="monthFilters"></div>
            </div>
            
            <!-- Actions -->
            <div class="filter-actions">
                <button class="btn-small btn-apply" onclick="applyFilterAndClose()">Apply Filter</button>
            </div>
            
            <!-- Config Section -->
            <div class="filter-group" style="margin-top: 20px; padding-top: 20px; border-top: 2px solid #e0e0e0;">
                <div class="filter-group-title">⚙️ Config</div>
                <div class="checkbox-toggle">
                    <input type="checkbox" id="dotStyleCheckbox" onclick="event.stopPropagation(); toggleMarkerStyle(); saveConfig();">
                    <label for="dotStyleCheckbox" onclick="event.preventDefault(); document.getElementById('dotStyleCheckbox').click();">Show markers as dots</label>
                </div>
                <div class="checkbox-toggle" style="margin-top: 10px;">
                    <input type="checkbox" id="showRouteCheckbox" onclick="event.stopPropagation(); toggleRoute(); saveConfig();">
                    <label for="showRouteCheckbox" onclick="event.preventDefault(); document.getElementById('showRouteCheckbox').click();">Show route</label>
                </div>
                
                <div id="routeOptions" style="margin-left: 24px; margin-top: 8px; display: none;">
                    <label style="display: block; margin-bottom: 8px; font-size: 13px; cursor: pointer;">
                        <input type="radio" name="routeOrder" value="chronological" checked onchange="updateRouteOrder()" style="cursor: pointer;">
                        <span style="margin-left: 4px;">Chronological (by date)</span>
                    </label>
                    <label style="display: block; font-size: 13px; cursor: pointer;">
                        <input type="radio" name="routeOrder" value="proximity" onchange="updateRouteOrder()" style="cursor: pointer;">
                        <span style="margin-left: 4px;">Travel path (nearest location)</span>
                    </label>
                </div>
            </div>
            
            <!-- Cache Management Section -->
            <div class="filter-group" style="margin-top: 20px; padding-top: 20px; border-top: 2px solid #e0e0e0;">
                <div class="filter-group-title">🗑️ Cache Management</div>
                <div style="display: flex; gap: 10px; align-items: center; margin-top: 10px;">
                    <button class="btn-small" style="flex: 1; background-color: #f44336; color: white; border: none;" onclick="confirmClearCache()">Clear All Cache & Data</button>
                    <button class="btn-small" style="width: 40px; height: 40px; padding: 0; background-color: white; color: #667eea; border: 2px solid #667eea; font-size: 18px;" onclick="exportData()" title="Export Data">💾</button>
                </div>
                <p style="font-size: 11px; color: #666; margin-top: 8px; line-height: 1.4;">This will remove all data. Export first to create a backup.</p>
            </div>
        </div>
    </div>
    
    <!-- Confirmation Dialog -->
    <div id="confirmDialog" style="display: none; position: fixed; top: 0; left: 0; right: 0; bottom: 0; background: rgba(0,0,0,0.5); z-index: 10000; align-items: center; justify-content: center;">
        <div style="background: white; padding: 30px; border-radius: 8px; max-width: 400px; margin: 20px; box-shadow: 0 4px 20px rgba(0,0,0,0.3);">
            <h3 style="margin: 0 0 15px 0; color: #333;">⚠️ Clear All Data?</h3>
            <p style="margin: 0 0 20px 0; color: #666; line-height: 1.5;">This will delete:<br>• All travel data (travel_data.json)<br>• Legacy cache files<br>• Generated maps<br><br>This action cannot be undone. You can export your data before clearing to create a backup.</p>
            <div style="display: flex; gap: 10px; justify-content: flex-end;">
                <button class="btn-small" style="background-color: #ccc; color: #333;" onclick="closeConfirmDialog()">Cancel</button>
                <button class="btn-small" style="background-color: #f44336; color: white;" onclick="clearCache()">Yes, Clear All</button>
            </div>
        </div>
    </div>
    
    <div class="filter-bar">
        <div class="filter-section">
            <span class="filter-label">Year:</span>
            <div class="year-filters" id="yearFilters"></div>
            <button class="btn-small" onclick="selectAllYears()">All</button>
            <button class="btn-small" onclick="clearAllYears()">None</button>
        </div>
        <div style="width: 100%; border-top: 1px solid #e0e0e0; margin: 5px 0;"></div>
        <div class="filter-section">
            <span class="filter-label">Month:</span>
            <div class="month-filters" id="monthFilters"></div>
            <button class="btn-small" onclick="selectAllMonths()">All</button>
            <button class="btn-small" onclick="clearAllMonths()">None</button>
        </div>
        <div class="filter-actions">
            <button class="btn-small btn-apply" onclick="applyFilter()">Apply Filter</button>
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
                <div class="sort-controls">
                    <label for="sortSelect" style="font-size: 0.85em;">Sort:</label>
                    <select id="sortSelect" onchange="sortPhotos()">
                        <option value="none">None</option>
                        <option value="date-desc">Date (Newest)</option>
                        <option value="date-asc">Date (Oldest)</option>
                        <option value="name">Name</option>
                    </select>
                </div>
            </div>
            <div class="photo-list single-column" id="photoList"></div>
        </div>
    </div>
    
    <!-- Lightbox for fullscreen photo view -->
    <div id="lightbox" class="lightbox">
        <button class="lightbox-close" onclick="closeLightbox()">×</button>
        <div class="lightbox-header">
            <div class="lightbox-title" id="lightboxTitle">Image Name</div>
            <button class="open-in-finder-btn" onclick="openInFinder()" title="Open in Finder">
                📁 Open in Finder
            </button>
        </div>
        <div class="lightbox-container">
            <div class="lightbox-content" id="lightboxContent">
                <img id="lightboxImg" src="" alt="" style="display: none;">
                <video id="lightboxVideo" controls style="display: none; max-width: 100%; max-height: 80vh;">
                    Your browser does not support the video tag.
                </video>
            </div>
            <div class="lightbox-metadata" id="lightboxMetadata">
                <div class="metadata-loading">Loading metadata...</div>
            </div>
        </div>
        <div class="lightbox-info" id="lightboxInfo">
            <button class="lightbox-nav prev" onclick="navigateLightbox(-1)">‹</button>
            <span id="lightboxInfoText">1 / 10</span>
            <button class="lightbox-nav next" onclick="navigateLightbox(1)">›</button>
        </div>
    </div>
    
    <script>
        let allLocations = [];
        let availableYears = [];
        let availableMonths = [];
        let selectedYears = new Set();
        let selectedMonths = new Set();
        let locationPhotos = {};  // Store photos for each location
        let currentPhotoPath = null;  // Store current photo path for opening in Finder
        
        // Load locations on page load
        window.addEventListener('load', async () => {
            await loadConfig();  // Load config first
            loadLocations();     // Then load locations
        });
        
        // Save config to server
        async function saveConfig() {
            const dotCheckbox = document.getElementById('dotStyleCheckbox');
            const routeCheckbox = document.getElementById('showRouteCheckbox');
            const routeOrder = document.querySelector('input[name="routeOrder"]:checked')?.value || 'chronological';
            
            const preferences = {
                map_config: {
                    showMarkersAsDots: dotCheckbox.checked,
                    showRoute: routeCheckbox.checked,
                    routeOrder: routeOrder
                },
                filters: {
                    selectedYears: Array.from(selectedYears),
                    selectedMonths: Array.from(selectedMonths)
                }
            };
            
            try {
                await fetch('/save_preferences', {
                    method: 'POST',
                    headers: {'Content-Type': 'application/json'},
                    body: JSON.stringify(preferences)
                });
            } catch (error) {
                console.error('Error saving preferences:', error);
            }
        }
        
        // Load config from server
        async function loadConfig() {
            try {
                const response = await fetch('/get_preferences');
                const prefs = await response.json();
                
                const showAsDots = prefs.map_config?.showMarkersAsDots || false;
                const showRoute = prefs.map_config?.showRoute || false;
                const routeOrder = prefs.map_config?.routeOrder || 'chronological';
                
                const dotCheckbox = document.getElementById('dotStyleCheckbox');
                if (dotCheckbox) {
                    dotCheckbox.checked = showAsDots;
                    // Apply the saved preference to the map
                    if (showAsDots) {
                        // Wait a bit for map to load
                        setTimeout(() => {
                            toggleMarkerStyle();
                        }, 1000);
                    }
                }
                
                const routeCheckbox = document.getElementById('showRouteCheckbox');
                if (routeCheckbox) {
                    routeCheckbox.checked = showRoute;
                    
                    // Set route order radio button
                    const routeOrderRadio = document.querySelector(`input[name="routeOrder"][value="${routeOrder}"]`);
                    if (routeOrderRadio) {
                        routeOrderRadio.checked = true;
                    }
                    
                    // Show/hide route options based on checkbox state
                    const routeOptions = document.getElementById('routeOptions');
                    if (routeOptions) {
                        routeOptions.style.display = showRoute ? 'block' : 'none';
                    }
                    
                    if (showRoute) {
                        setTimeout(() => {
                            toggleRoute();
                        }, 1000);
                    }
                }
                
                // Load filter selections
                if (prefs.filters?.selectedYears && prefs.filters.selectedYears.length > 0) {
                    selectedYears = new Set(prefs.filters.selectedYears);
                }
                
                if (prefs.filters?.selectedMonths && prefs.filters.selectedMonths.length > 0) {
                    selectedMonths = new Set(prefs.filters.selectedMonths);
                }
            } catch (error) {
                console.error('Error loading preferences:', error);
            }
        }
        
        // Toggle filter panel
        function toggleFilterPanel() {
            const panel = document.getElementById('filterPanel');
            const overlay = document.getElementById('filterOverlay');
            const hamburger = document.querySelector('.hamburger-menu');
            
            panel.classList.toggle('show');
            overlay.classList.toggle('show');
            hamburger.classList.toggle('active');
            
            // Prevent body scroll when panel is open
            if (panel.classList.contains('show')) {
                document.body.style.overflow = 'hidden';
            } else {
                document.body.style.overflow = '';
            }
        }
        
        // Apply filter and close panel
        function applyFilterAndClose() {
            applyFilter();
            toggleFilterPanel();
        }
        
        // Toggle marker style between icon and dot
        function toggleMarkerStyle() {
            const checkbox = document.getElementById('dotStyleCheckbox');
            const mapContainer = document.getElementById('map');
            
            if (!mapContainer) {
                console.log('Map container not found');
                return;
            }
            
            // First try to find markers directly in the map container (Folium inserts HTML directly)
            let markers = mapContainer.querySelectorAll('.leaflet-marker-icon');
            
            if (markers.length > 0) {
                console.log('Found markers directly in map container:', markers.length);
                markers.forEach(marker => {
                    if (checkbox.checked) {
                        marker.classList.add('marker-dot');
                    } else {
                        marker.classList.remove('marker-dot');
                    }
                });
                return;
            }
            
            // If not found directly, try iframe
            const iframe = mapContainer.querySelector('iframe');
            
            if (!iframe) {
                console.log('No markers or iframe found');
                return;
            }
            
            console.log('Iframe found, accessing content');
            
            try {
                const iframeDoc = iframe.contentDocument || iframe.contentWindow.document;
                if (!iframeDoc) {
                    console.log('Cannot access iframe document');
                    return;
                }
                
                // Inject CSS into iframe if not already there
                if (!iframeDoc.getElementById('marker-dot-styles')) {
                    const style = iframeDoc.createElement('style');
                    style.id = 'marker-dot-styles';
                    style.textContent = `
                        .leaflet-marker-icon.marker-dot {
                            width: 12px !important;
                            height: 12px !important;
                            border-radius: 50% !important;
                            margin-left: -6px !important;
                            margin-top: -6px !important;
                            padding: 0 !important;
                            border: 2px solid white !important;
                            box-shadow: 0 2px 5px rgba(0,0,0,0.4) !important;
                            overflow: hidden !important;
                        }
                        .leaflet-marker-icon.marker-dot > * {
                            display: none !important;
                        }
                        .leaflet-marker-icon.marker-dot > div:first-child {
                            display: block !important;
                            width: 100% !important;
                            height: 100% !important;
                            border-radius: 50% !important;
                            transform: none !important;
                            position: static !important;
                            border: none !important;
                        }
                    `;
                    iframeDoc.head.appendChild(style);
                    console.log('Injected marker-dot styles into iframe');
                }
                
                // Find all marker divs
                markers = iframeDoc.querySelectorAll('.leaflet-marker-icon');
                console.log('Found markers in iframe:', markers.length);
                
                if (markers.length === 0) {
                    console.log('No markers found in iframe');
                    return;
                }
                
                markers.forEach(marker => {
                    if (checkbox.checked) {
                        marker.classList.add('marker-dot');
                    } else {
                        marker.classList.remove('marker-dot');
                    }
                });
                console.log('Applied marker-dot class to', markers.length, 'markers');
            } catch (e) {
                console.error('Error accessing iframe:', e);
            }
        }
        
        // Toggle route display
        function toggleRoute() {
            const checkbox = document.getElementById('showRouteCheckbox');
            const routeOptions = document.getElementById('routeOptions');
            
            // Show/hide route options
            if (routeOptions) {
                routeOptions.style.display = checkbox.checked ? 'block' : 'none';
            }
            
            drawRoute();
        }
        
        // Update route when ordering method changes
        function updateRouteOrder() {
            saveConfig();
            drawRoute();
        }
        
        // Calculate distance between two coordinates (Haversine formula)
        function calculateDistance(lat1, lon1, lat2, lon2) {
            const R = 6371; // Earth's radius in km
            const dLat = (lat2 - lat1) * Math.PI / 180;
            const dLon = (lon2 - lon1) * Math.PI / 180;
            const a = Math.sin(dLat/2) * Math.sin(dLat/2) +
                     Math.cos(lat1 * Math.PI / 180) * Math.cos(lat2 * Math.PI / 180) *
                     Math.sin(dLon/2) * Math.sin(dLon/2);
            const c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1-a));
            return R * c;
        }
        
        // Order locations by geographical proximity (nearest neighbor algorithm)
        function orderByProximity(locations) {
            if (locations.length <= 1) return locations;
            
            const ordered = [];
            const remaining = [...locations];
            
            // Start with the location that has the earliest timestamp
            let current = remaining.reduce((earliest, loc) => 
                loc.timestamp < earliest.timestamp ? loc : earliest
            );
            
            ordered.push(current);
            remaining.splice(remaining.indexOf(current), 1);
            
            // Greedily pick nearest unvisited location
            while (remaining.length > 0) {
                let nearest = null;
                let minDistance = Infinity;
                
                for (const loc of remaining) {
                    const dist = calculateDistance(current.lat, current.lon, loc.lat, loc.lon);
                    if (dist < minDistance) {
                        minDistance = dist;
                        nearest = loc;
                    }
                }
                
                if (nearest) {
                    ordered.push(nearest);
                    remaining.splice(remaining.indexOf(nearest), 1);
                    current = nearest;
                }
            }
            
            return ordered;
        }
        
        // Draw route on map
        function drawRoute() {
            const checkbox = document.getElementById('showRouteCheckbox');
            const mapContainer = document.getElementById('map');
            
            console.log('drawRoute called, checkbox checked:', checkbox?.checked);
            
            if (!mapContainer) {
                console.log('Map container not found');
                return;
            }
            
            // Get all current locations with coordinates
            const locations = [];
            if (window.locationPhotos) {
                for (const markerId in window.locationPhotos) {
                    const data = window.locationPhotos[markerId];
                    if (data.lat && data.lon && data.photos && data.photos.length > 0) {
                        // Get earliest photo date for sorting
                        let earliestDate = null;
                        let earliestTimestamp = Infinity;
                        
                        data.photos.forEach(photo => {
                            const dateStr = photo.date || photo.capturedDate;
                            if (dateStr) {
                                const timestamp = new Date(dateStr).getTime();
                                if (!isNaN(timestamp) && timestamp < earliestTimestamp) {
                                    earliestTimestamp = timestamp;
                                    earliestDate = dateStr;
                                }
                            }
                        });
                        
                        // If no valid photo date found, try to parse from month string (e.g., "January 2025")
                        if (!earliestDate && data.month) {
                            const monthStr = data.month;
                            const monthMap = {
                                'January': '01', 'February': '02', 'March': '03', 'April': '04',
                                'May': '05', 'June': '06', 'July': '07', 'August': '08',
                                'September': '09', 'October': '10', 'November': '11', 'December': '12'
                            };
                            
                            const parts = monthStr.split(' ');
                            if (parts.length === 2 && monthMap[parts[0]]) {
                                earliestDate = `${parts[1]}-${monthMap[parts[0]]}-01`;
                                earliestTimestamp = new Date(earliestDate).getTime();
                            }
                        }
                        
                        locations.push({
                            lat: data.lat,
                            lon: data.lon,
                            date: earliestDate,
                            timestamp: earliestTimestamp,
                            markerId: markerId,
                            location: data.location
                        });
                    }
                }
            }
            
            if (locations.length < 2) {
                console.log('Not enough locations to draw a route (need at least 2)');
                return;
            }
            
            // Get route ordering preference
            const routeOrder = document.querySelector('input[name="routeOrder"]:checked')?.value || 'chronological';
            
            // Sort locations based on selected method
            let orderedLocations;
            if (routeOrder === 'proximity') {
                console.log('Using proximity-based ordering (nearest neighbor)');
                orderedLocations = orderByProximity(locations);
            } else {
                console.log('Using chronological ordering (by date)');
                orderedLocations = [...locations].sort((a, b) => {
                    if (!isFinite(a.timestamp)) return 1;
                    if (!isFinite(b.timestamp)) return -1;
                    return a.timestamp - b.timestamp;
                });
            }
            
            console.log('Route locations found:', orderedLocations.length);
            console.log(`Locations in ${routeOrder} order:`);
            orderedLocations.forEach((loc, idx) => {
                const dateObj = new Date(loc.timestamp);
                console.log(`  ${idx + 1}. ${loc.date || 'No date'} (${dateObj.toLocaleDateString()}) - ${loc.location || 'Unknown'} - (${loc.lat.toFixed(4)}, ${loc.lon.toFixed(4)})`);
            });
            
            // Try to access iframe
            const iframe = mapContainer.querySelector('iframe');
            
            if (!iframe) {
                console.log('No iframe found');
                return;
            }
            
            try {
                const iframeWindow = iframe.contentWindow;
                const iframeDoc = iframe.contentDocument || iframeWindow.document;
                
                if (!iframeDoc) {
                    console.log('Cannot access iframe document');
                    return;
                }
                
                // Remove existing route
                const existingScript = iframeDoc.getElementById('route-remover');
                if (existingScript) {
                    existingScript.remove();
                }
                
                const removeScript = iframeDoc.createElement('script');
                removeScript.id = 'route-remover';
                removeScript.textContent = `
                    if (window.travelRouteLine) {
                        try {
                            window.travelRouteLine.remove();
                            console.log('Removed existing route');
                        } catch(e) {
                            console.log('Error removing route:', e);
                        }
                        window.travelRouteLine = null;
                    }
                `;
                iframeDoc.body.appendChild(removeScript);
                
                if (!checkbox.checked) {
                    console.log('Route checkbox unchecked, route removed');
                    return;
                }
                
                // Add route drawing script
                const script = iframeDoc.createElement('script');
                script.id = 'route-drawer-' + Date.now();
                script.textContent = `
                    (function() {
                        console.log('Drawing route - starting...');
                        
                        // Wait a bit to ensure map is fully loaded
                        setTimeout(function() {
                            console.log('Drawing route - timeout complete');
                            
                            // Find the Leaflet map instance
                            let map = null;
                            for (let key in window) {
                                if (window[key] && window[key]._container && window[key].addLayer) {
                                    map = window[key];
                                    console.log('Found map instance with key:', key);
                                    break;
                                }
                            }
                            
                            if (!map) {
                                console.error('Leaflet map instance not found');
                                console.log('Window keys:', Object.keys(window).filter(k => k.includes('map') || k.includes('Map')));
                                return;
                            }
                            
                            console.log('Map instance found successfully');
                            
                            // Create coordinates array
                            const coords = ${JSON.stringify(orderedLocations.map(loc => [loc.lat, loc.lon]))};
                            console.log('Drawing route with', coords.length, 'points:', coords.slice(0, 3));
                            
                            // Check if Leaflet is available
                            if (typeof L === 'undefined') {
                                console.error('Leaflet (L) is not defined');
                                return;
                            }
                            
                            console.log('Leaflet is available, version:', L.version || 'unknown');
                            
                            // Create polyline
                            if (L.polyline) {
                                try {
                                    window.travelRouteLine = L.polyline(coords, {
                                        color: '#FF0000',
                                        weight: 5,
                                        opacity: 1.0,
                                        dashArray: '10, 10',
                                        lineJoin: 'round'
                                    }).addTo(map);
                                    
                                    console.log('✓ Route polyline added to map successfully!');
                                    console.log('Route bounds:', window.travelRouteLine.getBounds());
                                } catch(e) {
                                    console.error('Error creating polyline:', e);
                                    console.error('Error stack:', e.stack);
                                }
                            } else {
                                console.error('L.polyline is not available');
                            }
                        }, 100);
                    })();
                `;
                iframeDoc.body.appendChild(script);
                console.log('Route drawing script injected');
                
            } catch (e) {
                console.error('Error in drawRoute:', e);
            }
        }
        
        // Cache management functions
        function exportData() {
            fetch('/export_data')
                .then(response => {
                    if (!response.ok) {
                        return response.json().then(data => {
                            throw new Error(data.error || 'Export failed');
                        });
                    }
                    return response.blob();
                })
                .then(blob => {
                    // Create download link
                    const url = window.URL.createObjectURL(blob);
                    const a = document.createElement('a');
                    a.href = url;
                    const timestamp = new Date().toISOString().replace(/:/g, '-').split('.')[0];
                    a.download = `travel_data_${timestamp}.json`;
                    document.body.appendChild(a);
                    a.click();
                    document.body.removeChild(a);
                    window.URL.revokeObjectURL(url);
                })
                .catch(error => {
                    console.error('Export error:', error);
                    alert('Error exporting data: ' + error.message);
                });
        }
        
        function confirmClearCache() {
            const dialog = document.getElementById('confirmDialog');
            if (dialog) {
                dialog.style.display = 'flex';
                // Prevent body scroll when dialog is open
                document.body.style.overflow = 'hidden';
            }
        }
        
        function closeConfirmDialog() {
            const dialog = document.getElementById('confirmDialog');
            if (dialog) {
                dialog.style.display = 'none';
                document.body.style.overflow = '';
            }
        }
        
        async function clearCache() {
            try {
                const response = await fetch('/clear_cache', {
                    method: 'POST',
                    headers: {
                        'Content-Type': 'application/json'
                    }
                });
                
                const result = await response.json();
                
                if (result.success) {
                    const filesDeleted = result.files ? result.files.join(', ') : 'cache files';
                    alert(`✓ Cache cleared successfully!\n\nDeleted: ${filesDeleted}\n\nNext extraction will re-scan all photos and videos from scratch.`);
                    closeConfirmDialog();
                } else {
                    alert('Error: ' + (result.error || 'Failed to clear cache'));
                }
            } catch (error) {
                console.error('Error clearing cache:', error);
                alert('Error: Failed to clear cache. Please try again.');
            }
        }
        
        // Close dialog on escape key
        document.addEventListener('keydown', function(e) {
            if (e.key === 'Escape') {
                closeConfirmDialog();
            }
        });
        
        // Close dialog when clicking outside
        document.getElementById('confirmDialog')?.addEventListener('click', function(e) {
            if (e.target === this) {
                closeConfirmDialog();
            }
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
            console.log('Loading locations...');
            fetch('/locations')
                .then(response => {
                    console.log('Response status:', response.status);
                    if (!response.ok) {
                        throw new Error(`HTTP error! status: ${response.status}`);
                    }
                    return response.json();
                })
                .then(data => {
                    console.log('Data loaded:', data);
                    allLocations = data.locations;
                    availableMonths = sortMonths(data.months.slice());
                    
                    // Extract unique years
                    const years = new Set();
                    data.months.forEach(month => {
                        const year = month.split(' ')[1];
                        years.add(year);
                    });
                    availableYears = Array.from(years).sort((a, b) => b - a);
                    
                    // If no filters are selected yet, select all by default
                    if (selectedYears.size === 0) {
                        selectedYears = new Set(availableYears);
                    }
                    if (selectedMonths.size === 0) {
                        selectedMonths = new Set(['January', 'February', 'March', 'April', 'May', 'June',
                                                  'July', 'August', 'September', 'October', 'November', 'December']);
                    }
                    
                    console.log('Rendering filters...');
                    renderYearFilters();
                    renderMonthFilters();
                    console.log('Applying filter...');
                    applyFilter();
                })
                .catch(error => {
                    console.error('Error loading locations:', error);
                    document.getElementById('loading').innerHTML = '<p>Error loading locations: ' + error.message + '</p>';
                });
        }
        
        function renderYearFilters() {
            const container = document.getElementById('yearFilters');
            container.innerHTML = '';
            
            availableYears.forEach(year => {
                const tag = document.createElement('div');
                tag.className = 'year-tag';
                if (selectedYears.has(year)) {
                    tag.classList.add('selected');
                }
                tag.textContent = year;
                tag.onclick = () => toggleYear(year, tag);
                container.appendChild(tag);
            });
        }
        
        function renderMonthFilters() {
            const container = document.getElementById('monthFilters');
            container.innerHTML = '';
            
            // Show month names only (not year-specific)
            const monthNames = ['January', 'February', 'March', 'April', 'May', 'June',
                               'July', 'August', 'September', 'October', 'November', 'December'];
            
            monthNames.forEach(monthName => {
                const tag = document.createElement('div');
                tag.className = 'month-tag';
                tag.textContent = monthName;
                const color = getMonthColor(monthName);
                
                if (selectedMonths.has(monthName)) {
                    tag.classList.add('selected');
                    tag.style.backgroundColor = color + '20';
                    tag.style.color = '#333';
                    tag.style.borderColor = color;
                    tag.style.fontWeight = '600';
                } else {
                    tag.style.backgroundColor = 'white';
                    tag.style.color = '#666';
                    tag.style.borderColor = '#ddd';
                    tag.style.fontWeight = 'normal';
                }
                
                tag.onclick = () => toggleMonth(monthName, tag);
                container.appendChild(tag);
            });
        }
        
        function toggleYear(year, element) {
            if (selectedYears.has(year)) {
                selectedYears.delete(year);
                element.classList.remove('selected');
            } else {
                selectedYears.add(year);
                element.classList.add('selected');
            }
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
        
        function selectAllYears() {
            selectedYears = new Set(availableYears);
            document.querySelectorAll('.year-tag').forEach(tag => {
                tag.classList.add('selected');
            });
        }
        
        function clearAllYears() {
            selectedYears.clear();
            document.querySelectorAll('.year-tag').forEach(tag => {
                tag.classList.remove('selected');
            });
        }
        
        function selectAllMonths() {
            const monthNames = ['January', 'February', 'March', 'April', 'May', 'June',
                               'July', 'August', 'September', 'October', 'November', 'December'];
            selectedMonths = new Set(monthNames);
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
            if (selectedYears.size === 0 || selectedMonths.size === 0) {
                alert('Please select at least one year and one month');
                return;
            }
            
            // Save filter selections
            saveConfig();
            
            document.getElementById('loading').style.display = 'block';
            document.getElementById('loadingText').textContent = 'Preparing data...';
            document.getElementById('loadingDetail').textContent = 'Filtering locations by selected years and months';
            document.getElementById('map').innerHTML = '';
            
            // Filter locations by both year and month
            const filteredLocations = allLocations.filter(loc => {
                const [monthName, year] = loc.month.split(' ');
                return selectedYears.has(year) && selectedMonths.has(monthName);
            });
            
            document.getElementById('loadingDetail').textContent = `Processing ${filteredLocations.length} locations...`;
            
            // Generate map
            fetch('/generate_filtered_map', {
                method: 'POST',
                headers: {
                    'Content-Type': 'application/json'
                },
                body: JSON.stringify({ 
                    locations: filteredLocations,
                    years: Array.from(selectedYears),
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
                        // Apply marker style based on saved config
                        setTimeout(() => {
                            const dotCheckbox = document.getElementById('dotStyleCheckbox');
                            if (dotCheckbox && dotCheckbox.checked) {
                                toggleMarkerStyle();
                            }
                            
                            const routeCheckbox = document.getElementById('showRouteCheckbox');
                            if (routeCheckbox && routeCheckbox.checked) {
                                toggleRoute();
                            }
                        }, 500);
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
            // Handle both string paths and photo objects with metadata
            currentPhotos = photos.map((photoData, index) => {
                const photoPath = typeof photoData === 'string' ? photoData : photoData.path;
                const fileName = photoPath.split('/').pop();
                
                // Always detect media type from file extension - don't trust cached value
                const ext = fileName.toLowerCase().split('.').pop();
                const videoExtensions = ['mp4', 'mov', 'm4v', 'avi', 'mkv', 'wmv', 'flv', 'webm', '3gp', 'mts'];
                const mediaType = videoExtensions.includes(ext) ? 'video' : 'photo';
                
                return {
                    path: photoPath,
                    fileName: fileName,
                    folderPath: getLastTwoFolders(photoPath),
                    location: typeof photoData === 'object' ? photoData.location : null,
                    lat: typeof photoData === 'object' ? photoData.lat : null,
                    lon: typeof photoData === 'object' ? photoData.lon : null,
                    capturedDate: typeof photoData === 'object' ? photoData.date : null,
                    mediaType: mediaType,
                    index: index
                };
            });
            
            // Count photos and videos separately
            const photoCount = currentPhotos.filter(p => p.mediaType === 'photo').length;
            const videoCount = currentPhotos.filter(p => p.mediaType === 'video').length;
            
            // Build count text
            const countParts = [];
            if (photoCount > 0) {
                countParts.push(`${photoCount} photo${photoCount !== 1 ? 's' : ''}`);
            }
            if (videoCount > 0) {
                countParts.push(`${videoCount} video${videoCount !== 1 ? 's' : ''}`);
            }
            const countText = countParts.length > 0 ? countParts.join(', ') : 'No media';
            
            // Update panel info
            document.getElementById('panelLocation').textContent = location;
            document.getElementById('panelMonth').textContent = month;
            document.getElementById('photoCountText').textContent = countText;
            
            // Render photos
            renderPhotos();
            
            // Show panel
            panel.classList.add('show');
        }
        
        function renderPhotos() {
            const photoList = document.getElementById('photoList');
            photoList.innerHTML = '';
            
            if (currentPhotos.length === 0) {
                photoList.innerHTML = '<p style="text-align: center; color: #999; padding: 20px;">No media available</p>';
                return;
            }
            
            currentPhotos.forEach((photo, index) => {
                const photoItem = document.createElement('div');
                photoItem.className = 'photo-item';
                
                const encodedPath = encodeURIComponent(photo.path.startsWith('/') ? photo.path : '/' + photo.path);
                
                // Use captured date from EXIF if available, otherwise extract from filename
                let dateStr = null;
                if (photo.capturedDate) {
                    const date = new Date(photo.capturedDate);
                    dateStr = date.toLocaleString('en-US', { 
                        year: 'numeric', 
                        month: 'short', 
                        day: 'numeric',
                        hour: '2-digit',
                        minute: '2-digit'
                    });
                } else {
                    dateStr = extractDateFromFilename(photo.fileName);
                }
                
                // Show folder path with filename for panel
                const displayName = photo.folderPath ? `${photo.folderPath}/${photo.fileName}` : photo.fileName;
                
                // Format coordinates if available
                const coordsStr = photo.lat && photo.lon ? 
                    `${photo.lat.toFixed(4)}, ${photo.lon.toFixed(4)}` : null;
                
                // Determine if this is a video
                const isVideo = photo.mediaType === 'video';
                
                // Create media element (video or image)
                let mediaHtml;
                if (isVideo) {
                    // For videos, show a card with "Open in Finder" button
                    mediaHtml = `
                        <div style="background: linear-gradient(135deg, #667eea 0%, #764ba2 100%); 
                                    padding: 40px 20px; text-align: center; color: white;
                                    border-radius: 8px; min-height: 200px; display: flex;
                                    flex-direction: column; justify-content: center; align-items: center;">
                            <div style="font-size: 64px; margin-bottom: 15px;">🎥</div>
                            <div style="font-size: 16px; font-weight: bold; margin-bottom: 10px;">Video File</div>
                            <div style="font-size: 12px; opacity: 0.9; margin-bottom: 20px; max-width: 200px;
                                        overflow: hidden; text-overflow: ellipsis; white-space: nowrap;">
                                ${photo.fileName}
                            </div>
                            <button onclick="openVideoInFinder('${photo.path.replace(/'/g, "\\'")}')"
                                    style="background: white; color: #667eea; border: none; padding: 12px 24px;
                                           border-radius: 25px; font-weight: bold; cursor: pointer;
                                           box-shadow: 0 4px 6px rgba(0,0,0,0.2); transition: all 0.3s;"
                                    onmouseover="this.style.transform='scale(1.05)'"
                                    onmouseout="this.style.transform='scale(1)'">
                                📁 Open in Finder
                            </button>
                        </div>
                    `;
                } else {
                    mediaHtml = `
                        <img src="/photo/${encodedPath}" 
                             alt="${photo.fileName}" 
                             onclick="openLightbox(${index})"
                             onerror="this.parentElement.innerHTML='<div style=&quot;padding: 20px; text-align: center; color: #999;&quot;>📸 Image not accessible<br><small>${photo.fileName}</small></div>'"
                             loading="lazy">
                    `;
                }
                
                photoItem.innerHTML = `
                    ${mediaHtml}
                    <div class="photo-info">${displayName}</div>
                    ${dateStr ? `<div class="photo-date">📅 ${dateStr}</div>` : ''}
                    ${photo.location ? `<div class="photo-location">📍 ${photo.location}</div>` : ''}
                    ${coordsStr ? `<div class="photo-coords">${coordsStr}</div>` : ''}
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
            
            if (sortValue === 'none') {
                // Reset to original order
                currentPhotos.sort((a, b) => a.index - b.index);
            } else if (sortValue === 'name') {
                currentPhotos.sort((a, b) => a.fileName.localeCompare(b.fileName));
            } else if (sortValue === 'date-asc' || sortValue === 'date-desc') {
                currentPhotos.sort((a, b) => {
                    // Use EXIF capturedDate if available, otherwise extract from filename
                    let dateA = a.capturedDate;
                    let dateB = b.capturedDate;
                    
                    // If no EXIF date, try filename
                    if (!dateA) {
                        const filenameDate = extractDateFromFilename(a.fileName);
                        dateA = filenameDate ? filenameDate : null;
                    }
                    if (!dateB) {
                        const filenameDate = extractDateFromFilename(b.fileName);
                        dateB = filenameDate ? filenameDate : null;
                    }
                    
                    // Handle missing dates
                    if (!dateA && !dateB) return 0;
                    if (!dateA) return 1;  // Put photos without dates at the end
                    if (!dateB) return -1;
                    
                    // Compare dates (ISO format works for both EXIF dates and YYYY-MM-DD)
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
            
            const isVideo = photo.mediaType === 'video';
            const lightboxImg = document.getElementById('lightboxImg');
            const lightboxVideo = document.getElementById('lightboxVideo');
            
            // Show/hide appropriate element
            if (isVideo) {
                // For videos, show a nice "Open in Finder" card instead of video player
                lightboxImg.style.display = 'none';
                lightboxVideo.style.display = 'none';
                
                // Create or update video message div
                let videoMsgDiv = document.getElementById('lightboxVideoMessage');
                if (!videoMsgDiv) {
                    videoMsgDiv = document.createElement('div');
                    videoMsgDiv.id = 'lightboxVideoMessage';
                    document.getElementById('lightboxContent').appendChild(videoMsgDiv);
                }
                
                videoMsgDiv.innerHTML = `
                    <div style="background: linear-gradient(135deg, #667eea 0%, #764ba2 100%); 
                                padding: 60px 40px; text-align: center; color: white;
                                border-radius: 16px; max-width: 500px; margin: auto;
                                box-shadow: 0 10px 40px rgba(0,0,0,0.3);">
                        <div style="font-size: 96px; margin-bottom: 20px;">🎥</div>
                        <div style="font-size: 24px; font-weight: bold; margin-bottom: 15px;">Video File</div>
                        <div style="font-size: 14px; opacity: 0.9; margin-bottom: 30px; word-break: break-all;">
                            ${photo.fileName}
                        </div>
                        <button onclick="openVideoInFinder('${photo.path.replace(/'/g, "\\'")}')"
                                style="background: white; color: #667eea; border: none; padding: 16px 32px;
                                       border-radius: 30px; font-size: 16px; font-weight: bold; cursor: pointer;
                                       box-shadow: 0 4px 12px rgba(0,0,0,0.3); transition: all 0.3s;"
                                onmouseover="this.style.transform='scale(1.1)'"
                                onmouseout="this.style.transform='scale(1)'">
                            🗂️ Open in Finder
                        </button>
                        <div style="font-size: 12px; opacity: 0.8; margin-top: 20px;">
                            Video will open in your default video player
                        </div>
                    </div>
                `;
                videoMsgDiv.style.display = 'flex';
                videoMsgDiv.style.alignItems = 'center';
                videoMsgDiv.style.justifyContent = 'center';
            } else {
                // Hide video message if exists
                const videoMsgDiv = document.getElementById('lightboxVideoMessage');
                if (videoMsgDiv) {
                    videoMsgDiv.style.display = 'none';
                }
                
                lightboxVideo.style.display = 'none';
                lightboxImg.style.display = 'block';
                lightboxImg.src = `/photo/${encodedPath}`;
            }
            
            // Build title with location info if available
            let titleText = photo.path;
            if (photo.location) {
                titleText = `${photo.location} - ${photo.fileName}`;
            }
            document.getElementById('lightboxTitle').textContent = titleText;
            
            // Show coordinates and date if available
            let infoText = `${index + 1} / ${currentPhotos.length}`;
            if (photo.capturedDate) {
                const date = new Date(photo.capturedDate);
                const dateStr = date.toLocaleString('en-US', { 
                    year: 'numeric', 
                    month: 'short', 
                    day: 'numeric',
                    hour: '2-digit',
                    minute: '2-digit'
                });
                infoText += ` | 📅 ${dateStr}`;
            }
            if (photo.lat && photo.lon) {
                infoText += ` | 📍 ${photo.lat.toFixed(4)}, ${photo.lon.toFixed(4)}`;
            }
            document.getElementById('lightboxInfoText').textContent = infoText;
            
            // Load metadata
            loadPhotoMetadata(photo.path);
            
            // Store current photo path for opening in Finder
            currentPhotoPath = photo.path;
            
            document.getElementById('lightbox').classList.add('show');
            
            // Update navigation button states
            updateLightboxButtons();
            
            // Prevent body scroll
            document.body.style.overflow = 'hidden';
        }
        
        function loadPhotoMetadata(photoPath) {
            const metadataContainer = document.getElementById('lightboxMetadata');
            metadataContainer.innerHTML = '<div class="metadata-loading">Loading metadata...</div>';
            
            // Encode the full path - Flask's path converter will handle the slashes
            const fullPath = photoPath.startsWith('/') ? photoPath : '/' + photoPath;
            const encodedPath = fullPath.split('/').map(part => encodeURIComponent(part)).join('/');
            
            console.log('Loading metadata for:', fullPath);
            
            fetch(`/photo_metadata${encodedPath}`)
                .then(response => response.json())
                .then(data => {
                    console.log('Metadata response:', data);
                    if (data.success && data.metadata) {
                        renderMetadata(data.metadata);
                    } else {
                        metadataContainer.innerHTML = `<div class="metadata-error">No metadata available${data.error ? ': ' + data.error : ''}</div>`;
                    }
                })
                .catch(error => {
                    console.error('Error loading metadata:', error);
                    metadataContainer.innerHTML = '<div class="metadata-error">Failed to load metadata</div>';
                });
        }
        
        function renderMetadata(metadata) {
            const metadataContainer = document.getElementById('lightboxMetadata');
            let html = '';
            
            // Category order and labels
            const categories = [
                { key: 'camera', label: 'Camera Info' },
                { key: 'settings', label: 'Photo Settings' },
                { key: 'datetime', label: 'Date & Time' },
                { key: 'image', label: 'Image Properties' },
                { key: 'other', label: 'Other Data' }
            ];
            
            categories.forEach(category => {
                if (metadata[category.key] && Object.keys(metadata[category.key]).length > 0) {
                    html += `<h3>${category.label}</h3>`;
                    
                    Object.entries(metadata[category.key]).forEach(([key, value]) => {
                        // Skip null or undefined values
                        if (value === null || value === undefined || value === '') return;
                        
                        // Format the key to be more readable
                        const formattedKey = key
                            .replace(/([A-Z])/g, ' $1')
                            .replace(/^./, str => str.toUpperCase())
                            .trim();
                        
                        html += `
                            <div class="metadata-item">
                                <span class="metadata-label">${formattedKey}:</span>
                                <span class="metadata-value">${value}</span>
                            </div>
                        `;
                    });
                }
            });
            
            if (html === '') {
                html = '<div class="metadata-error">No metadata available</div>';
            }
            
            metadataContainer.innerHTML = html;
        }
        
        function closeLightbox() {
            // Pause video if playing
            const lightboxVideo = document.getElementById('lightboxVideo');
            if (lightboxVideo && !lightboxVideo.paused) {
                lightboxVideo.pause();
            }
            
            document.getElementById('lightbox').classList.remove('show');
            document.body.style.overflow = '';
            // Clear metadata
            document.getElementById('lightboxMetadata').innerHTML = '<div class="metadata-loading">Loading metadata...</div>';
        }
        
        function updateLightboxButtons() {
            const prevBtn = document.querySelector('.lightbox-nav.prev');
            const nextBtn = document.querySelector('.lightbox-nav.next');
            
            // Disable prev button at first photo
            if (currentLightboxIndex === 0) {
                prevBtn.disabled = true;
                prevBtn.style.opacity = '0.3';
                prevBtn.style.cursor = 'not-allowed';
            } else {
                prevBtn.disabled = false;
                prevBtn.style.opacity = '1';
                prevBtn.style.cursor = 'pointer';
            }
            
            // Disable next button at last photo
            if (currentLightboxIndex === currentPhotos.length - 1) {
                nextBtn.disabled = true;
                nextBtn.style.opacity = '0.3';
                nextBtn.style.cursor = 'not-allowed';
            } else {
                nextBtn.disabled = false;
                nextBtn.style.opacity = '1';
                nextBtn.style.cursor = 'pointer';
            }
        }
        
        function navigateLightbox(direction) {
            const newIndex = currentLightboxIndex + direction;
            
            // Check boundaries
            if (newIndex < 0 || newIndex >= currentPhotos.length) {
                return; // Don't navigate beyond boundaries
            }
            
            // Pause current video if playing
            const lightboxVideo = document.getElementById('lightboxVideo');
            if (lightboxVideo && !lightboxVideo.paused) {
                lightboxVideo.pause();
            }
            
            currentLightboxIndex = newIndex;
            
            const photo = currentPhotos[currentLightboxIndex];
            const encodedPath = encodeURIComponent(photo.path.startsWith('/') ? photo.path : '/' + photo.path);
            
            const isVideo = photo.mediaType === 'video';
            const lightboxImg = document.getElementById('lightboxImg');
            
            // Show/hide appropriate element
            if (isVideo) {
                lightboxImg.style.display = 'none';
                lightboxVideo.style.display = 'block';
                lightboxVideo.src = `/photo/${encodedPath}`;
            } else {
                lightboxVideo.style.display = 'none';
                lightboxImg.style.display = 'block';
                lightboxImg.src = `/photo/${encodedPath}`;
            }
            
            // Build title with location info if available
            let titleText = photo.path;
            if (photo.location) {
                titleText = `${photo.location} - ${photo.fileName}`;
            }
            document.getElementById('lightboxTitle').textContent = titleText;
            
            // Show coordinates and date if available
            let infoText = `${currentLightboxIndex + 1} / ${currentPhotos.length}`;
            if (photo.capturedDate) {
                const date = new Date(photo.capturedDate);
                const dateStr = date.toLocaleString('en-US', { 
                    year: 'numeric', 
                    month: 'short', 
                    day: 'numeric',
                    hour: '2-digit',
                    minute: '2-digit'
                });
                infoText += ` | 📅 ${dateStr}`;
            }
            if (photo.lat && photo.lon) {
                infoText += ` | 📍 ${photo.lat.toFixed(4)}, ${photo.lon.toFixed(4)}`;
            }
            document.getElementById('lightboxInfoText').textContent = infoText;
            
            // Load metadata for the new photo
            loadPhotoMetadata(photo.path);
            
            // Store current photo path for opening in Finder
            currentPhotoPath = photo.path;
            
            // Update button states
            updateLightboxButtons();
        }
        
        function openVideoInFinder(videoPath) {
            console.log('Opening video in Finder:', videoPath);
            
            fetch('/open_in_finder', {
                method: 'POST',
                headers: {
                    'Content-Type': 'application/json'
                },
                body: JSON.stringify({
                    file_path: videoPath
                })
            })
            .then(response => response.json())
            .then(data => {
                if (data.success) {
                    console.log('Video opened in Finder');
                } else {
                    console.error('Failed to open video:', data.error);
                    alert('Failed to open file: ' + data.error);
                }
            })
            .catch(error => {
                console.error('Error:', error);
                alert('Error: ' + error.message);
            });
        }
        
        function openInFinder() {
            if (!currentPhotoPath) {
                console.error('No photo path available');
                return;
            }
            
            console.log('Opening in Finder:', currentPhotoPath);
            
            fetch('/open_in_finder', {
                method: 'POST',
                headers: {
                    'Content-Type': 'application/json'
                },
                body: JSON.stringify({
                    file_path: currentPhotoPath
                })
            })
            .then(response => response.json())
            .then(data => {
                if (data.success) {
                    console.log('File revealed in Finder');
                    // Show a brief success message
                    const btn = document.querySelector('.open-in-finder-btn');
                    const originalText = btn.textContent;
                    btn.textContent = '✓ Opened!';
                    btn.style.background = 'linear-gradient(135deg, #28a745 0%, #20c997 100%)';
                    setTimeout(() => {
                        btn.textContent = originalText;
                        btn.style.background = '';
                    }, 2000);
                } else {
                    console.error('Failed to open in Finder:', data.error);
                    alert('Failed to open file: ' + data.error);
                }
            })
            .catch(error => {
                console.error('Error opening in Finder:', error);
                alert('Error: ' + error.message);
            });
        }
        
        // Keyboard navigation for lightbox and filter panel
        document.addEventListener('keydown', function(e) {
            const lightbox = document.getElementById('lightbox');
            const filterPanel = document.getElementById('filterPanel');
            
            if (lightbox.classList.contains('show')) {
                if (e.key === 'Escape') {
                    closeLightbox();
                } else if (e.key === 'ArrowLeft' && currentLightboxIndex > 0) {
                    navigateLightbox(-1);
                } else if (e.key === 'ArrowRight' && currentLightboxIndex < currentPhotos.length - 1) {
                    navigateLightbox(1);
                }
            } else if (filterPanel.classList.contains('show') && e.key === 'Escape') {
                toggleFilterPanel();
            }
        });
        
        // Wrapper function to be called from iframe
        function showPhotosFromMap(markerId) {
            console.log('showPhotosFromMap called for marker:', markerId);
            const data = window.locationPhotos[markerId];
            if (data) {
                console.log('Found photo data:', data);
                // Extract location name from the data
                const locationName = data.location || markerId;
                showPhotos(locationName, data.month, data.photos);
            } else {
                console.error('No photo data found for marker:', markerId);
            }
        }
        
        // Handle marker click - geocode and show photos
        window.handleMarkerClick = function(markerId) {
            console.log('handleMarkerClick called for marker:', markerId);
            
            const data = window.locationPhotos[markerId];
            if (!data) {
                console.error('No photo data found for marker:', markerId);
                console.log('Available markers:', Object.keys(window.locationPhotos));
                return;
            }
            
            console.log('Found photo data:', data);
            
            // Check if location needs geocoding
            if (data.location && data.location.includes('Cluster at')) {
                console.log('Geocoding cluster:', data.cluster_id);
                
                // Show photos immediately with current location
                showPhotos(data.location, data.month, data.photos);
                
                // Geocode in background
                fetch('/geocode_cluster', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({
                        cluster_id: data.cluster_id,
                        lat: data.lat,
                        lon: data.lon,
                        month: data.month.split(',')[0].trim()
                    })
                })
                .then(response => response.json())
                .then(result => {
                    if (result.success) {
                        console.log('Geocoded location:', result.location);
                        // Update the location display in the photo panel
                        const locationElem = document.getElementById('panelLocation');
                        if (locationElem) {
                            locationElem.textContent = result.location;
                        }
                        // Update in global data
                        window.locationPhotos[markerId].location = result.location;
                        
                        // Update marker popup and tooltip in the map iframe
                        updateMarkerLocation(markerId, result.location, data.lat, data.lon);
                    }
                })
                .catch(err => console.error('Geocoding error:', err));
            } else {
                // Location already known, just show photos
                showPhotos(data.location, data.month, data.photos);
            }
        };
        
        // Update marker location after geocoding
        function updateMarkerLocation(markerId, locationName, lat, lon) {
            console.log('Updating marker popup for:', markerId, locationName);
            
            // Update allLocations array if it exists (for next map regeneration)
            if (window.allLocations) {
                window.allLocations.forEach(loc => {
                    if (loc.location && loc.location.includes('Cluster at') && 
                        Math.abs(loc.latitude - lat) < 0.001 && 
                        Math.abs(loc.longitude - lon) < 0.001) {
                        loc.location = locationName;
                    }
                });
            }
            
            // Try to update the popup in the Folium iframe
            try {
                const mapContainer = document.getElementById('map');
                if (!mapContainer) return;
                
                // Find the iframe created by Folium
                const iframe = mapContainer.querySelector('iframe');
                if (!iframe) return;
                
                const iframeDoc = iframe.contentDocument || iframe.contentWindow.document;
                if (!iframeDoc) return;
                
                // Find all popup content divs
                const popupContents = iframeDoc.querySelectorAll('.leaflet-popup-content');
                popupContents.forEach(popup => {
                    const heading = popup.querySelector('h4');
                    if (heading && heading.textContent.includes('Cluster at')) {
                        const coordMatch = heading.textContent.match(/\(([0-9.]+),\s*([0-9.]+)\)/);
                        if (coordMatch) {
                            const popupLat = parseFloat(coordMatch[1]);
                            const popupLon = parseFloat(coordMatch[2]);
                            // Check if this is the marker we geocoded
                            if (Math.abs(popupLat - lat) < 0.001 && Math.abs(popupLon - lon) < 0.001) {
                                heading.innerHTML = '📍 ' + locationName;
                                console.log('Popup updated successfully');
                            }
                        }
                    }
                });
                
                // Also update tooltips if visible
                const tooltips = iframeDoc.querySelectorAll('.leaflet-tooltip');
                tooltips.forEach(tooltip => {
                    if (tooltip.textContent.includes('Cluster at')) {
                        const coordMatch = tooltip.textContent.match(/\(([0-9.]+),\s*([0-9.]+)\)/);
                        if (coordMatch) {
                            const tooltipLat = parseFloat(coordMatch[1]);
                            const tooltipLon = parseFloat(coordMatch[2]);
                            if (Math.abs(tooltipLat - lat) < 0.001 && Math.abs(tooltipLon - lon) < 0.001) {
                                tooltip.textContent = locationName;
                                console.log('Tooltip updated successfully');
                            }
                        }
                    }
                });
                
            } catch (e) {
                console.log('Could not update popup/tooltip:', e.message);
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
        
        .data-management {
            margin-top: 30px;
            padding-top: 30px;
            border-top: 2px solid #e0e0e0;
        }
        
        .data-management h2 {
            font-size: 1.2em;
            color: #333;
            margin-bottom: 15px;
        }
        
        .data-actions {
            display: flex;
            gap: 10px;
            flex-wrap: wrap;
        }
        
        .btn-import, .btn-export {
            flex: 1;
            min-width: 150px;
            padding: 12px 20px;
            border-radius: 8px;
            font-size: 14px;
            font-weight: 600;
            cursor: pointer;
            transition: transform 0.2s, box-shadow 0.2s;
            border: none;
        }
        
        .btn-export {
            background: #4caf50;
            color: white;
        }
        
        .btn-export:hover {
            transform: translateY(-2px);
            box-shadow: 0 5px 20px rgba(76, 175, 80, 0.4);
        }
        
        .btn-import {
            background: #2196f3;
            color: white;
        }
        
        .btn-import:hover {
            transform: translateY(-2px);
            box-shadow: 0 5px 20px rgba(33, 150, 243, 0.4);
        }
        
        #fileInput {
            display: none;
        }
        
        .data-info {
            margin-top: 10px;
            padding: 10px;
            background: #f5f5f5;
            border-radius: 6px;
            font-size: 0.9em;
            color: #666;
        }
    </style>
</head>
<body>
    <div class="container">
        <h1>🗺️ Travel Location Extractor</h1>
        <p class="subtitle">Extract GPS data from photos and visualize your travels on an interactive map</p>
        
        <div class="checkbox-group">
            <input type="checkbox" id="useExistingCsv" onchange="togglePathInput()">
            <label for="useExistingCsv">Use existing cache (skip extraction)</label>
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
        
        <div id="actions" class="actions">
            <button class="btn btn-secondary" onclick="window.open('/map', '_blank')">
                🗺️ View Map
            </button>
        </div>
        
        <!-- Data Import/Export Section -->
        <div class="data-management">
            <h2>📦 Data Management</h2>
            <div class="data-actions">
                <button class="btn-export" onclick="exportData()">
                    💾 Export All Data
                </button>
                <button class="btn-import" onclick="document.getElementById('fileInput').click()">
                    📥 Import Data
                </button>
            </div>
            <input type="file" id="fileInput" accept=".json" onchange="importData(event)">
            <div class="data-info">
                <strong>💡 Tip:</strong> Export your data to backup all locations and cache. Import to restore or share data across devices.
            </div>
        </div>
    </div>
    
    <script>
        let statusCheckInterval;
        let allLocations = [];
        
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
                        let progressMsg = data.progress;
                        
                        // Add file progress if in scanning phase
                        if (data.current_step === 'scanning' && data.total_files > 0) {
                            const percent = Math.round((data.files_scanned / data.total_files) * 100);
                            progressMsg = `${data.progress}<br><span style="font-size: 0.9em;">📄 Scanned ${data.files_scanned} / ${data.total_files} files (${percent}%)</span>`;
                        }
                        
                        showStatus('info', '<span class="spinner"></span>' + progressMsg);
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
                    `;
                    actionsDiv.classList.add('show');
                })
                .catch(error => {
                    showStatus('error', 'Error loading data: ' + error.message + '. Please run extraction first.');
                    document.getElementById('extractBtn').disabled = false;
                });
        }
        
        function showStatus(type, message) {
            const statusDiv = document.getElementById('status');
            statusDiv.className = 'status ' + type;
            statusDiv.innerHTML = message;
            statusDiv.style.display = 'block';
        }
        
        function exportData() {
            showStatus('info', '<span class="spinner"></span>Exporting data...');
            
            fetch('/export_data')
                .then(response => {
                    if (!response.ok) {
                        return response.json().then(data => {
                            throw new Error(data.error || 'Export failed');
                        });
                    }
                    return response.blob();
                })
                .then(blob => {
                    // Create download link
                    const url = window.URL.createObjectURL(blob);
                    const a = document.createElement('a');
                    a.href = url;
                    const timestamp = new Date().toISOString().replace(/:/g, '-').split('.')[0];
                    a.download = `travel_data_${timestamp}.json`;
                    document.body.appendChild(a);
                    a.click();
                    window.URL.revokeObjectURL(url);
                    document.body.removeChild(a);
                    
                    showStatus('success', '✓ Data exported successfully! Check your downloads folder.');
                    setTimeout(() => {
                        document.getElementById('status').style.display = 'none';
                    }, 3000);
                })
                .catch(error => {
                    showStatus('error', 'Export failed: ' + error.message);
                });
        }
        
        function importData(event) {
            const file = event.target.files[0];
            if (!file) return;
            
            showStatus('info', '<span class="spinner"></span>Importing data...');
            
            const formData = new FormData();
            formData.append('file', file);
            
            fetch('/import_data', {
                method: 'POST',
                body: formData
            })
            .then(response => response.json())
            .then(data => {
                if (data.success) {
                    const stats = data.stats || {};
                    const message = `✓ ${data.message}<br><small>Cached files: ${stats.cached_files || 0} | Locations: ${stats.locations || 0}</small>`;
                    showStatus('success', message);
                    
                    // Reset file input
                    event.target.value = '';
                    
                    // Show actions
                    document.getElementById('actions').classList.add('show');
                } else {
                    showStatus('error', 'Import failed: ' + (data.error || 'Unknown error'));
                    event.target.value = '';
                }
            })
            .catch(error => {
                showStatus('error', 'Import failed: ' + error.message);
                event.target.value = '';
            });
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
    
    app.run(debug=True, host='0.0.0.0', port=5001)
