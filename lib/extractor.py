"""Core extraction logic and data processing."""

from datetime import datetime
from collections import defaultdict, Counter

from .exif_handler import (
    get_exif_data, get_gps_info, get_lat_lon,
    get_date_from_exif, get_date_from_filename
)
from .geocoding import get_location_from_coordinates, normalize_location
from .file_scanner import collect_media_files
from .cache import ExtractionCache


class LocationExtractor:
    """Main class for extracting location data from media files."""
    
    def __init__(self, geolocator, progress_callback=None, use_cache=True, cache_file='.extraction_cache.json'):
        """Initialize the extractor.
        
        Args:
            geolocator: Geocoding service instance
            progress_callback: Optional callback function(scanned, total)
            use_cache: Whether to use file-based caching (default True)
            cache_file: Path to cache file (default .extraction_cache.json)
        """
        self.geolocator = geolocator
        self.progress_callback = progress_callback
        self.use_cache = use_cache
        self.extraction_cache = ExtractionCache(cache_file) if use_cache else None
        self.geocoding_cache = {}
        self.cache_coords = defaultdict(list)
        self.cache_hits = 0
        self.cache_misses = 0
        
    def process_files(self, folder_paths):
        """Process all media files and extract location data.
        
        Args:
            folder_paths: Single path string or list of path strings
            
        Returns:
            Dictionary of location data organized by month and location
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
                lambda: {'folders': set(), 'coords': [], 'photos': []}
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
                    month, location, lat, lon, folder, photo_path = result
                    location_data[month][location]['folders'].add(folder)
                    location_data[month][location]['coords'].append((lat, lon))
                    location_data[month][location]['photos'].append(photo_path)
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
        print(f"Unique geocoding regions: {len(self.geocoding_cache)}")
        print(f"{'-' * 60}\n")
        
        # Refine locations based on photo density
        location_data = self._refine_locations(location_data)
        
        return location_data
    
    def _process_single_file(self, file_path):
        """Process a single file and extract location data.
        
        Returns:
            Tuple of (month, location, lat, lon, folder, photo_path) or None
        """
        # Check file cache first
        if self.extraction_cache:
            cached_data = self.extraction_cache.get_file_data(file_path)
            if cached_data:
                self.cache_hits += 1
                # Update cache_coords for refinement
                lat, lon = cached_data['lat'], cached_data['lon']
                cache_key = (round(lat * 2) / 2, round(lon * 2) / 2)
                self.cache_coords[cache_key].append((lat, lon))
                return (
                    cached_data['month'],
                    cached_data['location'],
                    lat, lon,
                    cached_data['folder'],
                    cached_data['photo_path']
                )
        
        self.cache_misses += 1
        
        # Get EXIF data
        exif_data = get_exif_data(file_path)
        if not exif_data:
            return None
        
        # Get GPS coordinates
        gps_info = get_gps_info(exif_data)
        lat, lon = get_lat_lon(gps_info)
        if not lat or not lon:
            return None
        
        # Get date
        date_obj = get_date_from_exif(exif_data)
        if not date_obj:
            date_obj = get_date_from_filename(file_path.name)
        if not date_obj:
            # Use file modification time as last resort
            date_obj = datetime.fromtimestamp(file_path.stat().st_mtime)
        
        # Get location using cache
        location = self._get_cached_location(lat, lon)
        if not location:
            return None
        
        month = date_obj.strftime('%B %Y')
        folder = str(file_path.parent)
        photo_path = str(file_path)
        
        # Cache the result for next time
        if self.extraction_cache:
            self.extraction_cache.set_file_data(file_path, {
                'month': month,
                'location': location,
                'lat': lat,
                'lon': lon,
                'folder': folder,
                'photo_path': photo_path,
                'date': date_obj.isoformat() if date_obj else None
            })
        
        return (month, location, lat, lon, folder, photo_path)
    
    def _get_cached_location(self, lat, lon):
        """Get location from coordinates using cache."""
        # Round coordinates for caching (to nearest 0.5 degree ~ 50km)
        cache_key = (round(lat * 2) / 2, round(lon * 2) / 2)
        
        # Store coordinates for this cache region
        self.cache_coords[cache_key].append((lat, lon))
        
        # Check persistent cache first
        if self.extraction_cache:
            cached_location = self.extraction_cache.get_geocoding(lat, lon, precision=1)
            if cached_location:
                location = cached_location['location']
                self.geocoding_cache[cache_key] = location
                return location
        
        # Check in-memory cache
        if cache_key in self.geocoding_cache:
            return self.geocoding_cache[cache_key]
        
        # First time seeing this region - geocode it
        location = get_location_from_coordinates(lat, lon, self.geolocator)
        location = normalize_location(location)
        self.geocoding_cache[cache_key] = location
        
        # Store in persistent cache
        if self.extraction_cache:
            self.extraction_cache.set_geocoding(lat, lon, location, precision=1)
        
        return location
    
    def _refine_locations(self, location_data):
        """Refine locations based on photo density clustering."""
        print("Refining locations based on photo density...")
        
        location_updates = {}
        
        for cache_key, coords_list in self.cache_coords.items():
            if len(coords_list) <= 1:
                continue
            
            # Group coordinates by 0.01 degree (about 1km) to find clusters
            coord_clusters = Counter()
            for lat, lon in coords_list:
                cluster_key = (round(lat, 2), round(lon, 2))
                coord_clusters[cluster_key] += 1
            
            if not coord_clusters:
                continue
            
            # Get the most common cluster
            most_common_cluster, count = coord_clusters.most_common(1)[0]
            
            # Check if we should re-geocode
            first_coord = coords_list[0]
            first_cluster = (round(first_coord[0], 2), round(first_coord[1], 2))
            
            if most_common_cluster != first_cluster and count > len(coords_list) * 0.3:
                # Re-geocode if most common cluster has 30%+ of photos
                new_location = get_location_from_coordinates(
                    most_common_cluster[0], most_common_cluster[1], 
                    self.geolocator
                )
                new_location = normalize_location(new_location)
                
                # Get the old location from our geocoding cache
                old_location = self.geocoding_cache.get(cache_key)
                if new_location and old_location and new_location != old_location:
                    location_updates[old_location] = new_location
                    # Update cache with new location
                    self.geocoding_cache[cache_key] = new_location
                    if self.extraction_cache:
                        self.extraction_cache.set_geocoding(
                            most_common_cluster[0], most_common_cluster[1], 
                            new_location, precision=1
                        )
                    print(f"  Updated {cache_key}: {old_location} -> {new_location} "
                          f"(based on {count}/{len(coords_list)} photos)")
        
        # Apply location updates
        if location_updates:
            print("\nApplying location updates to data...")
            updated_location_data = defaultdict(
                lambda: defaultdict(
                    lambda: {'folders': set(), 'coords': [], 'photos': []}
                )
            )
            
            for month, locations_dict in location_data.items():
                for old_location, data in locations_dict.items():
                    new_location = location_updates.get(old_location, old_location)
                    updated_location_data[month][new_location]['folders'].update(data['folders'])
                    updated_location_data[month][new_location]['coords'].extend(data['coords'])
                    updated_location_data[month][new_location]['photos'].extend(data['photos'])
            
            location_data = updated_location_data
        
        print(f"{'-' * 60}\n")
        return location_data
