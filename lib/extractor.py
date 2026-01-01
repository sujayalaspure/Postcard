"""Core extraction logic and data processing."""

from datetime import datetime
from collections import defaultdict, Counter
import math

from .exif_handler import (
    get_exif_data, get_gps_info, get_lat_lon,
    get_date_from_exif, get_date_from_filename
)
from .file_scanner import collect_media_files, PHOTO_EXTENSIONS, VIDEO_EXTENSIONS
from .cache import ExtractionCache

# Import video handler
try:
    from .video_handler import get_video_gps, get_video_date, is_video_file
    VIDEO_SUPPORT = True
except ImportError:
    VIDEO_SUPPORT = False
    print("Warning: Video support not available. Install ffmpeg/exiftool for video metadata extraction.")


class LocationExtractor:
    """Main class for extracting location data from media files."""
    
    def __init__(self, geolocator=None, progress_callback=None, use_cache=True, cache_file='.extraction_cache.json'):
        """Initialize the extractor.
        
        Args:
            geolocator: Geocoding service instance (optional, not used in direct mode)
            progress_callback: Optional callback function(scanned, total)
            use_cache: Whether to use file-based caching (default True)
            cache_file: Path to cache file (default .extraction_cache.json)
        """
        self.geolocator = geolocator
        self.progress_callback = progress_callback
        self.use_cache = use_cache
        self.extraction_cache = ExtractionCache(cache_file) if use_cache else None
        self.clusters = []  # List of coordinate clusters
        self.cache_hits = 0
        self.cache_misses = 0
        self.cluster_radius_km = 10  # 10km clustering radius
        
    def process_files(self, folder_paths):
        """Process all media files and extract location data.
        
        Args:
            folder_paths: Single path string or list of path strings
            
        Returns:
            Dictionary of location data organized by month and cluster
        """
        # Collect all media files
        media_files = collect_media_files(folder_paths)
        
        print(f"Found {len(media_files)} media files to process\n")
        
        # Initialize progress
        if self.progress_callback:
            self.progress_callback(0, len(media_files))
        
        # Process each file
        location_data = defaultdict(
            lambda: defaultdict(
                lambda: {'folders': set(), 'coords': [], 'photos': [], 'dates': []}
            )
        )
        
        processed = 0
        with_location = 0
        skipped = 0
        
        for idx, file_path in enumerate(media_files, 1):
            if idx % 100 == 0 or idx == len(media_files):
                print(f"Progress: {idx}/{len(media_files)} files | Found: {with_location} locations", end='\r')
            
            # Update progress callback every 10 files
            if self.progress_callback and (idx % 10 == 0 or idx == len(media_files)):
                self.progress_callback(idx, len(media_files))
            
            try:
                result = self._process_single_file(file_path)
                if result:
                    month, cluster_id, lat, lon, folder, photo_path, date_obj = result
                    location_data[month][cluster_id]['folders'].add(folder)
                    location_data[month][cluster_id]['coords'].append((lat, lon))
                    location_data[month][cluster_id]['photos'].append(photo_path)
                    location_data[month][cluster_id]['dates'].append(date_obj)
                    with_location += 1
                    processed += 1
                else:
                    skipped += 1
                    processed += 1
            except Exception as e:
                skipped += 1
                if idx <= 5:  # Print first few errors for debugging
                    print(f"\nError processing {file_path.name}: {e}")
                continue
        
        # Save cache if enabled
        if self.extraction_cache:
            self.extraction_cache.save()
        
        print(f"\n\n{'-' * 60}")
        print(f"Total files found: {len(media_files)}")
        print(f"Processed: {processed} files")
        print(f"Files with location: {with_location}")
        print(f"Skipped (no EXIF): {skipped}")
        if self.use_cache:
            print(f"Cache hits: {self.cache_hits} | Cache misses: {self.cache_misses}")
            cache_ratio = (self.cache_hits / (self.cache_hits + self.cache_misses) * 100) if (self.cache_hits + self.cache_misses) > 0 else 0
            print(f"Cache hit rate: {cache_ratio:.1f}%")
        print(f"Total clusters created: {len(self.clusters)}")
        print(f"{'-' * 60}\n")
        
        return location_data
    
    def _process_single_file(self, file_path):
        """Process a single file and extract location data.
        
        Returns:
            Tuple of (month, cluster_id, lat, lon, folder, photo_path, date_obj) or None
        """
        # Check file cache first
        if self.extraction_cache:
            cached_data = self.extraction_cache.get_file_data(file_path)
            if cached_data:
                self.cache_hits += 1
                lat, lon = cached_data['lat'], cached_data['lon']
                cluster_id = cached_data.get('cluster_id')
                
                # If no cluster_id in cache, assign one
                if not cluster_id:
                    cluster_id = self._find_or_create_cluster(lat, lon)
                    # Update cache with cluster_id
                    cached_data['cluster_id'] = cluster_id
                    if self.extraction_cache:
                        self.extraction_cache.set_file_data(file_path, cached_data)
                
                date_obj = datetime.fromisoformat(cached_data['date']) if cached_data.get('date') else None
                return (
                    cached_data['month'],
                    cluster_id,
                    lat, lon,
                    cached_data['folder'],
                    cached_data['photo_path'],
                    date_obj
                )
        
        self.cache_misses += 1
        
        # Check if this is a video file
        is_video = VIDEO_SUPPORT and is_video_file(file_path)
        
        lat = None
        lon = None
        date_obj = None
        
        if is_video:
            # Extract metadata from video
            lat, lon = get_video_gps(file_path)
            if lat and lon:
                date_str = get_video_date(file_path)
                if date_str:
                    try:
                        # Parse ISO format date
                        date_obj = datetime.fromisoformat(date_str)
                    except ValueError:
                        pass
        else:
            # Extract metadata from photo
            exif_data = get_exif_data(file_path)
            if not exif_data:
                return None
            
            # Get GPS coordinates
            gps_info = get_gps_info(exif_data)
            lat, lon = get_lat_lon(gps_info)
            
            if lat and lon:
                # Get date
                date_obj = get_date_from_exif(exif_data)
                if not date_obj:
                    date_obj = get_date_from_filename(file_path.name)
        
        # If no GPS coordinates found, skip this file
        if not lat or not lon:
            return None
        
        # If no date found, use file modification time as last resort
        if not date_obj:
            date_obj = datetime.fromtimestamp(file_path.stat().st_mtime)
        
        # Find or create cluster for this coordinate
        cluster_id = self._find_or_create_cluster(lat, lon)
        
        month = date_obj.strftime('%B %Y')
        folder = str(file_path.parent)
        photo_path = str(file_path)
        
        # Determine media type
        media_type = 'video' if is_video else 'photo'
        
        # Cache the result for next time
        if self.extraction_cache:
            self.extraction_cache.set_file_data(file_path, {
                'month': month,
                'cluster_id': cluster_id,
                'lat': lat,
                'lon': lon,
                'folder': folder,
                'photo_path': photo_path,
                'date': date_obj.isoformat() if date_obj else None,
                'media_type': media_type
            })
        
        return (month, cluster_id, lat, lon, folder, photo_path, date_obj)
    
    def _haversine_distance(self, lat1, lon1, lat2, lon2):
        """Calculate distance between two points in kilometers using Haversine formula."""
        # Earth radius in kilometers
        R = 6371.0
        
        # Convert to radians
        lat1_rad = math.radians(lat1)
        lon1_rad = math.radians(lon1)
        lat2_rad = math.radians(lat2)
        lon2_rad = math.radians(lon2)
        
        # Haversine formula
        dlat = lat2_rad - lat1_rad
        dlon = lon2_rad - lon1_rad
        a = math.sin(dlat / 2)**2 + math.cos(lat1_rad) * math.cos(lat2_rad) * math.sin(dlon / 2)**2
        c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a))
        distance = R * c
        
        return distance
    
    def _find_or_create_cluster(self, lat, lon):
        """Find existing cluster within radius or create new one.
        
        Args:
            lat: Latitude
            lon: Longitude
            
        Returns:
            Cluster ID (string)
        """
        # Check if coordinate falls within existing cluster
        for cluster in self.clusters:
            cluster_lat, cluster_lon = cluster['center']
            distance = self._haversine_distance(lat, lon, cluster_lat, cluster_lon)
            
            if distance <= self.cluster_radius_km:
                # Add to existing cluster and update center (weighted average)
                cluster['coords'].append((lat, lon))
                cluster['count'] += 1
                
                # Recalculate center as average of all coordinates
                avg_lat = sum(c[0] for c in cluster['coords']) / len(cluster['coords'])
                avg_lon = sum(c[1] for c in cluster['coords']) / len(cluster['coords'])
                cluster['center'] = (avg_lat, avg_lon)
                
                return cluster['id']
        
        # No existing cluster found - create new one
        cluster_id = f"cluster_{len(self.clusters)}"
        self.clusters.append({
            'id': cluster_id,
            'center': (lat, lon),
            'coords': [(lat, lon)],
            'count': 1
        })
        
        return cluster_id
