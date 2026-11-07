"""Merge fresh extraction results into the unified travel_data.json structure."""

from collections import defaultdict
from pathlib import Path

from .clustering import haversine_km

# How close (km) an old named location must be to a new cluster center, in the
# same month, for its place name to carry over.
NAME_CARRY_KM = 3.0


def _norm_root(path):
    return str(Path(str(path).strip('"').strip("'")).expanduser()).rstrip('/')


def _under(photo, roots):
    return any(photo == r or photo.startswith(r + '/') for r in roots)


def _mean(coords):
    return (sum(c[0] for c in coords) / len(coords), sum(c[1] for c in coords) / len(coords))


def merge_extraction(unified, location_data, scanned_paths, file_cache=None):
    """Replace everything under ``scanned_paths`` with the fresh results.

    A re-scan is authoritative for the folders it covered: old locations are
    stripped of photos under those folders (and dropped if nothing is left),
    then the fresh clusters are added. Locations for folders that were not
    re-scanned are kept untouched. Place names from ``/geocode_cluster`` carry
    over to the new cluster nearest (<= 3 km, same month).

    Args:
        unified: dict loaded from travel_data.json (modified in place)
        location_data: LocationExtractor.process_files() result
        scanned_paths: folder paths that were scanned
        file_cache: optional ExtractionCache.cache['files'] dict; entries for
            photos referenced by locations are copied into unified['cache']

    Returns:
        dict with counts: kept, replaced, added, names_carried
    """
    roots = [_norm_root(p) for p in scanned_paths]
    old_locations = unified.get('locations', [])

    kept, replaced = [], []
    for loc in old_locations:
        photos = list(dict.fromkeys(loc.get('photos', [])))  # dedupe, keep order
        outside = [p for p in photos if not _under(p, roots)]
        if len(outside) < len(photos):
            replaced.append(loc)
        if outside:
            loc = dict(loc, photos=outside)
            kept.append(loc)

    # Named old locations by month, for carrying names onto new clusters.
    named = defaultdict(list)
    for loc in replaced:
        if loc.get('location_name') and loc.get('latitude') is not None:
            named[loc.get('month')].append(loc)

    kept_index = {(loc.get('month'), loc.get('cluster_id')): loc for loc in kept}
    added = names_carried = 0
    for month, clusters in location_data.items():
        for cluster_id, data in clusters.items():
            photos = list(dict.fromkeys(data['photos']))
            lat, lon = _mean(data['coords'])
            folders = sorted(data.get('folders', []))

            existing = kept_index.get((month, cluster_id))
            if existing:  # same place/month from a folder that wasn't re-scanned
                n_old = len(existing['photos'])
                existing['photos'] = list(dict.fromkeys(existing['photos'] + photos))
                n = n_old + len(photos)
                existing['latitude'] = (existing['latitude'] * n_old + lat * len(photos)) / n
                existing['longitude'] = (existing['longitude'] * n_old + lon * len(photos)) / n
                existing['folder_paths'] = sorted(set(existing.get('folder_paths', [])) | set(folders))
                continue

            new_loc = {
                'month': month,
                'cluster_id': cluster_id,
                'latitude': lat,
                'longitude': lon,
                'photos': photos,
                'folder_paths': folders,
            }
            candidates = [
                (haversine_km(lat, lon, o['latitude'], o['longitude']), o['location_name'])
                for o in named.get(month, [])
            ]
            candidates = [c for c in candidates if c[0] <= NAME_CARRY_KM]
            if candidates:
                new_loc['location_name'] = min(candidates)[1]
                names_carried += 1
            kept.append(new_loc)
            kept_index[(month, cluster_id)] = new_loc
            added += 1

    unified['locations'] = kept

    # Keep unified['cache'] in step with the locations it describes.
    referenced = {p for loc in kept for p in loc.get('photos', [])}
    cache = {k: v for k, v in unified.get('cache', {}).items()
             if v.get('path') in referenced and not _under(v.get('path', ''), roots)}
    if file_cache:
        for key, entry in file_cache.items():
            if entry.get('path') in referenced:
                cache[key] = entry
    unified['cache'] = cache

    return {'kept': len(kept) - added, 'replaced': len(replaced), 'added': added,
            'names_carried': names_carried}
