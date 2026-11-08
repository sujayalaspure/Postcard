#!/usr/bin/env python3
"""Export reference.json from the Python app's extraction cache.

Reads python_code/data/.extraction_cache.json (read-only) and writes a sorted list of
{path, kind, lat, lon, local_date, date_source, gps_source}. Only cache entries with
data.v == 2 are trusted. Used to compare the Swift extractor against the Python one.
"""
import argparse
import json
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_INPUT = REPO_ROOT / "python_code" / "data" / ".extraction_cache.json"
DEFAULT_OUTPUT = REPO_ROOT / "mac_app" / "Scripts" / "reference.json"


def normalize_date(value):
    """Return 'YYYY-MM-DDTHH:MM:SS' or None. Accepts 'YYYY-MM-DD HH:MM:SS' and ISO variants."""
    if not value or not isinstance(value, str):
        return None
    s = value.strip().replace(" ", "T")
    return s[:19] if len(s) >= 19 else s


def build_reference(cache):
    rows = []
    for entry in (cache.get("files") or {}).values():
        data = entry.get("data") or {}
        if data.get("v") != 2 or not entry.get("path"):
            continue
        rows.append({
            "path": entry["path"],
            "kind": data.get("media_type"),
            "lat": data.get("lat"),
            "lon": data.get("lon"),
            "local_date": normalize_date(data.get("date")),
            "date_source": data.get("date_source"),
            "gps_source": data.get("gps_source"),
        })
    rows.sort(key=lambda r: r["path"])
    return rows


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--input", type=Path, default=DEFAULT_INPUT)
    p.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = p.parse_args(argv)
    with open(args.input, encoding="utf-8") as f:
        cache = json.load(f)
    rows = build_reference(cache)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(rows, f, indent=1, ensure_ascii=False)
        f.write("\n")
    print(f"Wrote {len(rows)} entries to {args.output}", file=sys.stderr)


if __name__ == "__main__":
    main()
