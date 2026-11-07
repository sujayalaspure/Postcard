#!/usr/bin/env python3
"""Visualize travel locations from data/travel_locations.csv on an interactive map."""

import sys
from pathlib import Path

# Allow running as a script (python cli/x.py) as well as a module (python -m cli.x)
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from lib.map_builder import parse_csv, create_map
from lib.paths import LOCATIONS_CSV_FILE, TRAVEL_MAP_FILE


def main():
    """Main function."""
    print("="*60)
    print("Travel Map Visualizer")
    print("="*60)
    
    # Find CSV file
    csv_file = LOCATIONS_CSV_FILE
    
    if not csv_file.exists():
        print(f"\nError: CSV file not found: {csv_file}")
        print("Please run cli/extract_travel_locations.py first to generate the CSV.\n")
        return
    
    # Ask for radius
    radius_input = input("\nEnter cluster radius in km (default: 50): ").strip()
    radius_km = 50
    if radius_input:
        try:
            radius_km = float(radius_input)
        except ValueError:
            print("Invalid input, using default 50km")
    
    # Parse CSV
    print(f"\nReading locations from: {csv_file}")
    locations = parse_csv(csv_file)
    print(f"Found {len(locations)} location entries")
    
    # Create map
    output_file = TRAVEL_MAP_FILE
    create_map(locations, str(output_file), radius_km)


if __name__ == "__main__":
    main()
