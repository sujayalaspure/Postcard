"""Core extraction logic and data processing."""

import bisect
import time
from collections import defaultdict, Counter
from datetime import datetime, timedelta
from pathlib import Path

from .cache import ExtractionCache
from .clustering import cluster_points, haversine_km
from .file_scanner import collect_media_files, validate_paths
from .paths import EXTRACTION_CACHE_FILE
from .metadata import extract_metadata, EXIFTOOL, FFPROBE

# Bump when extraction logic changes so stale cached results are re-read.
#   2: capture-time fixes (DateTimeOriginal, local video time), DJI SRT GPS,
#      GPS validation, negative results cached.
CACHE_VERSION = 2

DEFAULT_CACHE_FILE = EXTRACTION_CACHE_FILE

# Flush newly read metadata to the cache file every N files during a run.
SAVE_EVERY = 500

# Date sources reliable enough to borrow GPS from a nearby-in-time photo.
_RELIABLE_DATE_SOURCES = {
    'EXIF:DateTimeOriginal', 'EXIF:CreateDate', 'XMP:DateTimeOriginal', 'XMP:CreateDate',
    'Keys:CreationDate', 'QuickTime:CreationDate', 'QuickTime:CreateDate',
    'QuickTime:MediaCreateDate', 'srt', 'filename',
}

# Kept for backward compatibility with callers that check this flag.
VIDEO_SUPPORT = bool(EXIFTOOL or FFPROBE)


class LocationExtractor:
    """Extract location data from photos and videos.

    Pipeline: scan -> cached/batched metadata read -> optional GPS inference
    for un-geotagged media -> deterministic clustering -> group by month.
    """

    def __init__(self, geolocator=None, progress_callback=None, use_cache=True,
                 cache_file=None, cluster_radius_km=10.0, infer_gps_minutes=30,
                 workers=None):
        """Initialize the extractor.

        Args:
            geolocator: unused (kept for API compatibility)
            progress_callback: optional callback(scanned, total)
            use_cache: use the on-disk metadata cache
            cache_file: cache path (default: data/.extraction_cache.json)
            cluster_radius_km: max distance from a photo to its cluster center
            infer_gps_minutes: give un-geotagged media the location of the
                closest-in-time geotagged item if within this many minutes
                (0 disables)
            workers: parallel metadata readers (default: 4)
        """
        self.geolocator = geolocator
        self.progress_callback = progress_callback
        self.use_cache = use_cache
        self.extraction_cache = (
            ExtractionCache(str(cache_file or DEFAULT_CACHE_FILE)) if use_cache else None
        )
        self.cluster_radius_km = cluster_radius_km
        self.infer_gps_minutes = infer_gps_minutes
        self.workers = workers
        self.clusters = {}
        self.cache_hits = 0
        self.cache_misses = 0
        self.stats = {}

    # ------------------------------------------------------------------
    def process_files(self, folder_paths):
        """Process all media files and extract location data.

        Args:
            folder_paths: single path string or list of path strings

        Returns:
            {month: {cluster_id: {'folders': set, 'coords': [(lat, lon)],
                                  'photos': [path], 'dates': [datetime],
                                  'media_types': [str]}}}
        """
        t0 = time.time()
        media_files = collect_media_files(folder_paths)
        total = len(media_files)
        print(f"Found {total} media files to process")
        self._progress(0, total)

        # ---- 1. cache lookup -------------------------------------------
        records = {}
        stats = {}
        todo = []
        for path in media_files:
            try:
                st = path.stat()
            except OSError:
                continue
            stats[path] = st
            data = (self.extraction_cache.get_file_data_stat(path, st, CACHE_VERSION)
                    if self.extraction_cache else None)
            if data:
                records[path] = data
                self.cache_hits += 1
            else:
                todo.append(path)
        self.cache_misses = len(todo)
        done = len(records)
        self._progress(done, total)
        t_scan = time.time()

        # ---- 2. batched metadata extraction ------------------------------
        if todo:
            print(f"Reading metadata for {len(todo)} files "
                  f"({'exiftool' if EXIFTOOL else 'Pillow/ffprobe fallback'})...")

            def on_progress(n):
                nonlocal done
                done += n
                self._progress(done, total)
                print(f"  Progress: {done}/{total}", end='\r')

            unsaved = 0

            def on_records(batch):
                """Store each finished batch; flush the cache to disk every
                SAVE_EVERY files so an interrupted run keeps what it read."""
                nonlocal unsaved
                for path, rec in batch.items():
                    rec['v'] = CACHE_VERSION
                    rec['folder'] = str(path.parent)
                    rec['photo_path'] = str(path)
                    if rec.get('date'):
                        rec['month'] = datetime.fromisoformat(rec['date']).strftime('%B %Y')
                    records[path] = rec
                    if self.extraction_cache and path in stats:
                        self.extraction_cache.set_file_data_stat(path, stats[path], rec)
                unsaved += len(batch)
                if self.extraction_cache and unsaved >= SAVE_EVERY:
                    self.extraction_cache.save()
                    unsaved = 0

            extract_metadata(todo, workers=self.workers, progress=on_progress,
                             on_records=on_records)
            print()
        t_meta = time.time()

        # ---- 3. infer GPS for un-geotagged media from nearby-in-time items
        inferred = self._infer_missing_gps(records)

        # ---- 4. cluster all geotagged items -----------------------------
        located = [p for p, r in records.items() if r.get('lat') is not None]
        located += [p for p in inferred if p not in records or records[p].get('lat') is None]
        coords = [inferred[p] if p in inferred else (records[p]['lat'], records[p]['lon'])
                  for p in located]
        labels, self.clusters = cluster_points(coords, self.cluster_radius_km)

        # ---- 5. group by month / cluster --------------------------------
        location_data = defaultdict(
            lambda: defaultdict(
                lambda: {'folders': set(), 'coords': [], 'photos': [], 'dates': [],
                         'media_types': []}
            )
        )
        for path, (lat, lon), cid in zip(located, coords, labels):
            rec = records[path]
            if not rec.get('date'):  # only if even stat() failed; month is required downstream
                continue
            date_obj = datetime.fromisoformat(rec['date'])
            entry = location_data[date_obj.strftime('%B %Y')][cid]
            entry['folders'].add(str(path.parent))
            entry['coords'].append((lat, lon))
            entry['photos'].append(str(path))
            entry['dates'].append(date_obj)
            entry['media_types'].append(rec.get('media_type', 'photo'))
            rec['cluster_id'] = cid  # web app reads this from the cache

        # ---- 6. persist cache --------------------------------------------
        if self.extraction_cache:
            for path, rec in records.items():
                if path in stats:
                    self.extraction_cache.set_file_data_stat(path, stats[path], rec)
            self.extraction_cache.save()

        self._print_summary(total, records, inferred, t0, t_scan, t_meta)
        return location_data

    # ------------------------------------------------------------------
    def _infer_missing_gps(self, records):
        """Borrow GPS from the closest-in-time geotagged item (within N minutes)."""
        if not self.infer_gps_minutes:
            return {}
        anchors = sorted(
            (datetime.fromisoformat(r['date']), r['lat'], r['lon'])
            for r in records.values()
            if r.get('lat') is not None and r.get('date')
            and r.get('date_source') in _RELIABLE_DATE_SOURCES
        )
        if not anchors:
            return {}
        times = [a[0] for a in anchors]
        window = timedelta(minutes=self.infer_gps_minutes)
        inferred = {}
        for path, rec in records.items():
            if rec.get('lat') is not None or not rec.get('date'):
                continue
            if rec.get('date_source') not in _RELIABLE_DATE_SOURCES:
                continue
            dt = datetime.fromisoformat(rec['date'])
            i = bisect.bisect_left(times, dt)
            candidates = [anchors[j] for j in (i - 1, i) if 0 <= j < len(anchors)]
            candidates = [c for c in candidates if abs(c[0] - dt) <= window]
            if not candidates:
                continue
            if len(candidates) == 2:
                before, after = candidates
                # Only trust it if the photos around it agree (not mid-transit).
                if haversine_km(before[1], before[2], after[1], after[2]) > self.cluster_radius_km:
                    continue
            best = min(candidates, key=lambda c: abs(c[0] - dt))
            inferred[path] = (best[1], best[2])
        return inferred

    # ------------------------------------------------------------------
    def _progress(self, scanned, total):
        if self.progress_callback:
            self.progress_callback(scanned, total)

    def _print_summary(self, total, records, inferred, t0, t_scan, t_meta):
        with_gps = sum(1 for r in records.values() if r.get('lat') is not None)
        gps_src = Counter(r.get('gps_source') for r in records.values() if r.get('lat') is not None)
        date_src = Counter(r.get('date_source') for r in records.values())
        self.stats = {
            'total_files': total, 'with_gps': with_gps, 'inferred_gps': len(inferred),
            'no_location': total - with_gps - len(inferred), 'clusters': len(self.clusters),
            'cache_hits': self.cache_hits, 'cache_misses': self.cache_misses,
            'seconds': round(time.time() - t0, 2),
        }
        print('-' * 60)
        print(f"Total files found:     {total}")
        print(f"With GPS:              {with_gps}  {dict(gps_src)}")
        print(f"GPS inferred by time:  {len(inferred)}")
        print(f"No location:           {self.stats['no_location']}")
        print(f"Date sources:          {dict(date_src.most_common())}")
        if self.use_cache:
            print(f"Cache hits: {self.cache_hits} | misses: {self.cache_misses}")
        print(f"Clusters:              {len(self.clusters)}")
        print(f"Time: scan+cache {t_scan - t0:.1f}s | metadata {t_meta - t_scan:.1f}s | "
              f"total {time.time() - t0:.1f}s")
        print('-' * 60)


def process_media_files(folder_paths, progress_callback=None):
    """Validate folder paths and extract location data from all media in them.

    Args:
        folder_paths: single path string or list of path strings
        progress_callback: optional callback(scanned, total)

    Returns:
        LocationExtractor.process_files() result ({} if no valid paths)
    """
    validated_paths = validate_paths(folder_paths)
    if not validated_paths:
        print("Error: No valid paths provided")
        return {}
    return LocationExtractor(progress_callback=progress_callback).process_files(validated_paths)
