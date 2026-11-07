"""Caching system for EXIF and geocoding data."""

import json
import hashlib
from pathlib import Path
from datetime import datetime


class ExtractionCache:
    """Cache for file EXIF data and geocoding results."""
    
    def __init__(self, cache_file=None):
        """Initialize cache with file path (default: data/.extraction_cache.json)."""
        if cache_file is None:
            from .paths import EXTRACTION_CACHE_FILE
            cache_file = EXTRACTION_CACHE_FILE
        self.cache_file = Path(cache_file)
        self.cache = self._load_cache()
        self.modified = False
    
    def _load_cache(self):
        """Load cache from disk."""
        if self.cache_file.exists():
            try:
                with open(self.cache_file, 'r', encoding='utf-8') as f:
                    data = json.load(f)
                data.setdefault('files', {})
                data.setdefault('geocoding', {})
                return data
            except (json.JSONDecodeError, IOError):
                return {'files': {}, 'geocoding': {}, 'version': '1.0'}
        return {'files': {}, 'geocoding': {}, 'version': '1.0'}
    
    def save(self):
        """Save cache to disk if modified (atomic: write temp file, then rename)."""
        if self.modified:
            tmp = self.cache_file.with_name(self.cache_file.name + '.tmp')
            try:
                with open(tmp, 'w', encoding='utf-8') as f:
                    json.dump(self.cache, f, separators=(',', ':'))
                tmp.replace(self.cache_file)
                self.modified = False
            except (IOError, OSError) as e:
                print(f"Warning: Could not save cache: {e}")
    
    def _get_file_key(self, file_path, stat_info):
        """Generate cache key for a file based on path, size, and mtime."""
        # Use file path, size, and modification time as key
        key_data = f"{file_path}|{stat_info.st_size}|{stat_info.st_mtime}"
        return hashlib.md5(key_data.encode()).hexdigest()
    
    def get_file_data_stat(self, file_path, stat_info, version=None):
        """Like get_file_data, but reuses a stat result and checks a data version."""
        cached = self.cache['files'].get(self._get_file_key(str(file_path), stat_info))
        if (cached and cached.get('size') == stat_info.st_size
                and cached.get('mtime') == stat_info.st_mtime):
            data = cached.get('data')
            if data and (version is None or data.get('v') == version):
                return data
        return None

    def set_file_data_stat(self, file_path, stat_info, data):
        """Like set_file_data, but reuses a stat result."""
        self.cache['files'][self._get_file_key(str(file_path), stat_info)] = {
            'path': str(file_path),
            'size': stat_info.st_size,
            'mtime': stat_info.st_mtime,
            'cached_at': datetime.now().isoformat(timespec='seconds'),
            'data': data,
        }
        self.modified = True

    def get_file_data(self, file_path):
        """Get cached file data if available and still valid.
        
        Args:
            file_path: Path object or string path to file
            
        Returns:
            Cached data dict or None if not cached or invalid
        """
        try:
            file_path = Path(file_path)
            stat_info = file_path.stat()
            file_key = self._get_file_key(str(file_path), stat_info)
            
            cached = self.cache['files'].get(file_key)
            if cached:
                # Verify file hasn't changed
                if (cached.get('size') == stat_info.st_size and 
                    cached.get('mtime') == stat_info.st_mtime):
                    return cached.get('data')
        except (OSError, IOError):
            pass
        return None
    
    def set_file_data(self, file_path, data):
        """Cache file extraction data.
        
        Args:
            file_path: Path object or string path to file
            data: Dictionary with lat, lon, location, date, etc.
        """
        try:
            file_path = Path(file_path)
            stat_info = file_path.stat()
            file_key = self._get_file_key(str(file_path), stat_info)
            
            self.cache['files'][file_key] = {
                'path': str(file_path),
                'size': stat_info.st_size,
                'mtime': stat_info.st_mtime,
                'cached_at': datetime.now().isoformat(),
                'data': data
            }
            self.modified = True
        except (OSError, IOError):
            pass
    
    def get_geocoding(self, lat, lon, precision=2):
        """Get cached geocoding result.
        
        Args:
            lat: Latitude
            lon: Longitude
            precision: Decimal places for rounding (default 2 = ~1km)
            
        Returns:
            Location string or None
        """
        key = f"{round(lat, precision)},{round(lon, precision)}"
        return self.cache['geocoding'].get(key)
    
    def set_geocoding(self, lat, lon, location, precision=2):
        """Cache geocoding result.
        
        Args:
            lat: Latitude
            lon: Longitude
            location: Location string
            precision: Decimal places for rounding (default 2 = ~1km)
        """
        key = f"{round(lat, precision)},{round(lon, precision)}"
        self.cache['geocoding'][key] = {
            'location': location,
            'cached_at': datetime.now().isoformat()
        }
        self.modified = True
    
    def get_stats(self):
        """Get cache statistics."""
        return {
            'total_files': len(self.cache['files']),
            'total_locations': len(self.cache['geocoding']),
            'cache_size_mb': self.cache_file.stat().st_size / 1024 / 1024 
                           if self.cache_file.exists() else 0
        }
    
    def clear_old_entries(self, days=30):
        """Remove cache entries older than specified days."""
        cutoff = datetime.now().timestamp() - (days * 24 * 3600)
        
        # Clear old file entries
        old_files = [
            key for key, val in self.cache['files'].items()
            if val.get('mtime', 0) < cutoff
        ]
        for key in old_files:
            del self.cache['files'][key]
        
        if old_files:
            self.modified = True
            print(f"Cleared {len(old_files)} old file cache entries")
