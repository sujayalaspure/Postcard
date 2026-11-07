"""Fast, accurate GPS + capture-time extraction for photos and videos.

Primary path: exiftool in batch mode (one process per chunk of files, several
chunks in parallel). This is 5-10x faster than spawning ffprobe/exiftool per
file and reads every format we care about (JPEG, HEIC, DNG/RAW, MOV, MP4).

Fallback path (exiftool missing): Pillow for photos, ffprobe for videos.

Every result is a plain dict:
    {
        'lat': float | None, 'lon': float | None,
        'date': 'YYYY-MM-DDTHH:MM:SS' (naive *local* capture time) | None,
        'date_source': str | None, 'gps_source': str | None,
        'media_type': 'photo' | 'video',
    }
"""

import json
import math
import os
import re
import shutil
import subprocess
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
from pathlib import Path

from .file_scanner import VIDEO_EXTENSIONS

EXIFTOOL = shutil.which('exiftool')
FFPROBE = shutil.which('ffprobe')

MIN_YEAR = 1990

# Tags requested from exiftool (-G gives "Group:Tag" keys, -n gives numbers)
_EXIFTOOL_TAGS = [
    '-Composite:GPSLatitude', '-Composite:GPSLongitude',
    '-XMP:GPSLatitude', '-XMP:GPSLongitude',
    '-EXIF:GPSLatitude', '-EXIF:GPSLongitude',
    '-EXIF:GPSLatitudeRef', '-EXIF:GPSLongitudeRef',
    '-EXIF:DateTimeOriginal', '-EXIF:CreateDate', '-EXIF:ModifyDate',
    '-EXIF:OffsetTimeOriginal',
    '-XMP:DateTimeOriginal', '-XMP:CreateDate',
    '-QuickTime:CreationDate', '-Keys:CreationDate',
    '-QuickTime:CreateDate', '-QuickTime:MediaCreateDate',
]


# ---------------------------------------------------------------------------
# Validation / parsing helpers
# ---------------------------------------------------------------------------

def valid_coords(lat, lon):
    """Return (lat, lon) as floats if they are plausible GPS coords, else (None, None).

    Rejects NaN/inf, out-of-range values and the (0, 0) "no fix" placeholder
    some cameras write.
    """
    try:
        lat = float(lat)
        lon = float(lon)
    except (TypeError, ValueError):
        return None, None
    if not (math.isfinite(lat) and math.isfinite(lon)):
        return None, None
    if not (-90.0 <= lat <= 90.0 and -180.0 <= lon <= 180.0):
        return None, None
    if abs(lat) < 1e-6 and abs(lon) < 1e-6:
        return None, None
    return lat, lon


_DATE_RE = re.compile(
    r'(\d{4})[:\-](\d{2})[:\-](\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?'
    r'(?:\.\d+)?\s*(Z|[+\-]\d{2}:?\d{2})?'
)


def parse_datetime(value, utc=False):
    """Parse an EXIF/QuickTime/ISO date string into a naive *local* datetime.

    - Values with an explicit offset ("+05:30") keep their local wall-clock time.
    - Values flagged ``utc=True`` (QuickTime CreateDate) or ending in "Z" are
      converted from UTC to this machine's local timezone.
    - Placeholder dates ("0000:00:00 ...") and implausible years return None.
    """
    if value is None:
        return None
    m = _DATE_RE.search(str(value))
    if not m:
        return None
    y, mo, d, h, mi, s, tz = m.groups()
    try:
        dt = datetime(int(y), int(mo), int(d), int(h), int(mi), int(s or 0))
    except ValueError:
        return None
    if tz == 'Z' or (utc and not tz):
        dt = dt.replace(tzinfo=timezone.utc).astimezone().replace(tzinfo=None)
    if dt.year < MIN_YEAR or dt.year > datetime.now().year + 1:
        return None
    return dt


_FILENAME_DATE_PATTERNS = [
    # 20250503191149 / 20250503_191149 / 2025-05-03 19.11.49 (DJI, Android, WhatsApp...)
    re.compile(r'(?<!\d)(\d{4})[-_]?(\d{2})[-_]?(\d{2})[-_ T]?(\d{2})[-_.:]?(\d{2})[-_.:]?(\d{2})(?!\d)'),
    re.compile(r'(?<!\d)(\d{4})[-_]?(\d{2})[-_]?(\d{2})(?!\d)'),
]


def date_from_filename(name):
    """Extract a capture time from common camera/phone filename patterns."""
    for pattern in _FILENAME_DATE_PATTERNS:
        for m in pattern.finditer(name):
            parts = [int(p) for p in m.groups()]
            try:
                dt = datetime(*parts)
            except ValueError:
                continue
            if MIN_YEAR <= dt.year <= datetime.now().year + 1:
                return dt
    return None


def _fmt(dt):
    return dt.isoformat(timespec='seconds') if dt else None


# ---------------------------------------------------------------------------
# DJI .SRT sidecars (drone videos store GPS only in the subtitle track)
# ---------------------------------------------------------------------------

_SRT_LAT = re.compile(r'latitude\s*[:=]\s*([+\-]?\d+\.\d+)', re.I)
_SRT_LON = re.compile(r'longitude\s*[:=]\s*([+\-]?\d+\.\d+)', re.I)
_SRT_GPS_OLD = re.compile(r'GPS\s*\(\s*([+\-]?\d+\.\d+)\s*,\s*([+\-]?\d+\.\d+)')  # GPS(lon, lat, alt)
_SRT_TIME = re.compile(r'(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})')


def read_dji_srt(srt_path, max_bytes=16384):
    """Return (lat, lon, datetime) from the first valid frame of a DJI SRT file."""
    try:
        with open(srt_path, 'r', encoding='utf-8', errors='ignore') as f:
            text = f.read(max_bytes)
    except OSError:
        return None, None, None
    dt = None
    tm = _SRT_TIME.search(text)
    if tm:
        dt = parse_datetime(tm.group(1))
    lat_m, lon_m = _SRT_LAT.findall(text), _SRT_LON.findall(text)
    for la, lo in zip(lat_m, lon_m):
        lat, lon = valid_coords(la, lo)
        if lat is not None:
            return lat, lon, dt
    for lo, la in _SRT_GPS_OLD.findall(text):  # older DJI firmware: GPS(lon, lat, alt)
        lat, lon = valid_coords(la, lo)
        if lat is not None:
            return lat, lon, dt
    return None, None, dt


def find_sidecar_srt(path):
    """Find a .SRT next to a video (same stem, any case)."""
    for ext in ('.SRT', '.srt'):
        cand = path.with_suffix(ext)
        if cand.exists():
            return cand
    return None


# ---------------------------------------------------------------------------
# Record building
# ---------------------------------------------------------------------------

def _first(tags, *keys):
    for k in keys:
        v = tags.get(k)
        if v not in (None, '', '-'):
            return v
    return None


def _gps_from_exiftool(tags):
    lat, lon = valid_coords(_first(tags, 'Composite:GPSLatitude'),
                            _first(tags, 'Composite:GPSLongitude'))
    if lat is not None:
        return lat, lon
    lat, lon = valid_coords(_first(tags, 'XMP:GPSLatitude'), _first(tags, 'XMP:GPSLongitude'))
    if lat is not None:
        return lat, lon
    lat, lon = valid_coords(_first(tags, 'EXIF:GPSLatitude'), _first(tags, 'EXIF:GPSLongitude'))
    if lat is not None:
        if str(tags.get('EXIF:GPSLatitudeRef', 'N')).strip().upper().startswith('S'):
            lat = -abs(lat)
        if str(tags.get('EXIF:GPSLongitudeRef', 'E')).strip().upper().startswith('W'):
            lon = -abs(lon)
        return lat, lon
    return None, None


def _date_from_exiftool(tags, is_video):
    """Pick the most trustworthy capture time. Returns (datetime, source)."""
    if is_video:
        # CreationDate carries the local offset (iPhone/Android); CreateDate is UTC.
        for key in ('Keys:CreationDate', 'QuickTime:CreationDate'):
            dt = parse_datetime(tags.get(key))
            if dt:
                return dt, key
        for key in ('XMP:DateTimeOriginal', 'XMP:CreateDate'):
            dt = parse_datetime(tags.get(key))
            if dt:
                return dt, key
        return None, None  # UTC CreateDate handled after filename/SRT checks
    for key in ('EXIF:DateTimeOriginal', 'EXIF:CreateDate', 'XMP:DateTimeOriginal', 'XMP:CreateDate'):
        dt = parse_datetime(tags.get(key))
        if dt:
            return dt, key
    return None, None


def build_record(path, tags):
    """Turn raw exiftool tags for ``path`` into a normalized metadata record."""
    path = Path(path)
    is_video = path.suffix.lower() in VIDEO_EXTENSIONS
    lat, lon = _gps_from_exiftool(tags)
    gps_source = 'metadata' if lat is not None else None
    dt, date_source = _date_from_exiftool(tags, is_video)

    if is_video and (lat is None or dt is None):
        srt = find_sidecar_srt(path)
        if srt:
            s_lat, s_lon, s_dt = read_dji_srt(srt)
            if lat is None and s_lat is not None:
                lat, lon, gps_source = s_lat, s_lon, 'srt'
            if dt is None and s_dt:
                dt, date_source = s_dt, 'srt'

    if dt is None:
        fdt = date_from_filename(path.name)
        if fdt and (fdt.hour or fdt.minute or fdt.second or not is_video):
            dt, date_source = fdt, 'filename'

    if dt is None and is_video:
        for key in ('QuickTime:CreateDate', 'QuickTime:MediaCreateDate'):
            dt = parse_datetime(tags.get(key), utc=True)
            if dt:
                date_source = key
                break

    if dt is None and not is_video:
        dt = parse_datetime(tags.get('EXIF:ModifyDate'))
        if dt:
            date_source = 'EXIF:ModifyDate'

    if dt is None:
        fdt = date_from_filename(path.name)
        if fdt:
            dt, date_source = fdt, 'filename'

    if dt is None:
        try:
            dt = datetime.fromtimestamp(path.stat().st_mtime)
            date_source = 'mtime'
        except OSError:
            pass

    return {
        'lat': lat,
        'lon': lon,
        'date': _fmt(dt),
        'date_source': date_source,
        'gps_source': gps_source,
        'media_type': 'video' if is_video else 'photo',
    }


# ---------------------------------------------------------------------------
# exiftool batch runner
# ---------------------------------------------------------------------------

def _run_exiftool(paths, fast):
    """Run one exiftool process over ``paths``; return {path_str: tags}."""
    args = [EXIFTOOL, '-json', '-n', '-G', '-q', '-q',
            '-charset', 'filename=utf8', '-api', 'LargeFileSupport=1']
    if fast:
        args.append('-fast2')  # safe for photos; breaks GPS on some videos
    args += _EXIFTOOL_TAGS
    args += ['-@', '-']
    try:
        proc = subprocess.run(
            args, input='\n'.join(str(p) for p in paths), capture_output=True,
            text=True, encoding='utf-8', errors='replace',
            timeout=60 + 5 * len(paths),
        )
        rows = json.loads(proc.stdout) if proc.stdout.strip() else []
    except (subprocess.TimeoutExpired, json.JSONDecodeError, OSError):
        rows = []
    return {row.get('SourceFile'): row for row in rows}


def _chunks(seq, n):
    for i in range(0, len(seq), n):
        yield seq[i:i + n]


def extract_metadata(paths, workers=None, chunk_size=40, progress=None, on_records=None):
    """Extract metadata for many files at once.

    Args:
        paths: list of Path
        workers: parallel exiftool processes / threads (default: 4 — the sweet
            spot for USB hard drives; more workers cause seek thrashing)
        chunk_size: files per exiftool invocation
        progress: optional callback(n_done_in_this_call)
        on_records: optional callback({Path: record}) for each finished batch,
            so callers can save progress incrementally

    Returns:
        dict {Path: record}
    """
    paths = list(paths)
    if not paths:
        return {}
    workers = workers or min(4, os.cpu_count() or 4)
    results = {}

    if EXIFTOOL:
        photos = [p for p in paths if p.suffix.lower() not in VIDEO_EXTENSIONS]
        videos = [p for p in paths if p.suffix.lower() in VIDEO_EXTENSIONS]
        jobs = [(c, True) for c in _chunks(photos, chunk_size)]
        jobs += [(c, False) for c in _chunks(videos, max(5, chunk_size // 4))]
        with ThreadPoolExecutor(max_workers=workers) as pool:
            futures = {pool.submit(_run_exiftool, chunk, fast): chunk for chunk, fast in jobs}
            for fut in as_completed(futures):
                chunk = futures[fut]
                tag_map = fut.result()
                batch = {}
                for p in chunk:
                    tags = tag_map.get(str(p))
                    if tags is None:  # exiftool chokes on odd paths: retry on its own
                        tags = _run_exiftool([p], p.suffix.lower() not in VIDEO_EXTENSIONS).get(str(p), {})
                    batch[p] = build_record(p, tags)
                results.update(batch)
                if on_records:
                    on_records(batch)
                if progress:
                    progress(len(chunk))
        return results

    # ---- Fallback: no exiftool ----
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futures = {pool.submit(_fallback_single, p): p for p in paths}
        for fut in as_completed(futures):
            p = futures[fut]
            try:
                results[p] = fut.result()
            except Exception:
                results[p] = build_record(p, {})
            if on_records:
                on_records({p: results[p]})
            if progress:
                progress(1)
    return results


def _fallback_single(path):
    """Extract metadata for one file with Pillow / ffprobe (no exiftool)."""
    if path.suffix.lower() in VIDEO_EXTENSIONS:
        tags = _ffprobe_tags(path)
    else:
        from .exif_handler import read_photo_tags
        tags = read_photo_tags(path)
    return build_record(path, tags)


def _ffprobe_tags(path):
    """Map ffprobe output onto the exiftool-style tag names build_record expects."""
    if not FFPROBE:
        return {}
    try:
        proc = subprocess.run(
            [FFPROBE, '-v', 'quiet', '-print_format', 'json', '-show_format', str(path)],
            capture_output=True, text=True, timeout=20,
        )
        fmt_tags = json.loads(proc.stdout).get('format', {}).get('tags', {})
    except (subprocess.TimeoutExpired, json.JSONDecodeError, OSError):
        return {}
    lower = {k.lower(): v for k, v in fmt_tags.items()}
    tags = {}
    if 'com.apple.quicktime.creationdate' in lower:
        tags['Keys:CreationDate'] = lower['com.apple.quicktime.creationdate']
    if 'creation_time' in lower:
        tags['QuickTime:CreateDate'] = lower['creation_time']  # UTC
    loc = lower.get('com.apple.quicktime.location.iso6709') or lower.get('location')
    if loc:
        m = re.match(r'\s*([+\-]\d+(?:\.\d+)?)([+\-]\d+(?:\.\d+)?)', loc)
        if m:
            tags['Composite:GPSLatitude'] = m.group(1)
            tags['Composite:GPSLongitude'] = m.group(2)
    return tags
