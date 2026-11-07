#!/usr/bin/env python3
"""Utility to manage the extraction cache."""

import sys
from pathlib import Path
import argparse

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from lib.cache import ExtractionCache
from lib.paths import EXTRACTION_CACHE_FILE


def main():
    parser = argparse.ArgumentParser(description='Manage extraction cache')
    parser.add_argument('action', choices=['stats', 'clear', 'clean'],
                       help='Action to perform')
    parser.add_argument('--days', type=int, default=30,
                       help='Days for clean action (default: 30)')
    parser.add_argument('--cache-file', default=str(EXTRACTION_CACHE_FILE),
                       help='Cache file path')
    
    args = parser.parse_args()
    cache = ExtractionCache(args.cache_file)
    
    if args.action == 'stats':
        stats = cache.get_stats()
        print("\n" + "=" * 60)
        print("CACHE STATISTICS")
        print("=" * 60)
        print(f"Cached files: {stats['total_files']:,}")
        print(f"Cached locations: {stats['total_locations']:,}")
        print(f"Cache size: {stats['cache_size_mb']:.2f} MB")
        print("=" * 60 + "\n")
    
    elif args.action == 'clear':
        cache_file = Path(args.cache_file)
        if cache_file.exists():
            cache_file.unlink()
            print(f"✓ Cache cleared: {args.cache_file}")
        else:
            print(f"No cache file found: {args.cache_file}")
    
    elif args.action == 'clean':
        cache.clear_old_entries(args.days)
        cache.save()
        print(f"✓ Cleaned entries older than {args.days} days")


if __name__ == '__main__':
    main()
