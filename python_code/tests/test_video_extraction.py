#!/usr/bin/env python3
"""
Test script to verify video metadata extraction capabilities.
"""

import sys
from pathlib import Path

# Add lib to path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from lib.video_handler import (
    is_video_file, 
    get_video_metadata, 
    get_video_gps, 
    get_video_date,
    extract_video_metadata_ffprobe,
    extract_video_metadata_exiftool
)


def test_video_file(video_path):
    """Test video metadata extraction on a single file."""
    video_path = Path(video_path)
    
    print("="*70)
    print(f"Testing Video: {video_path.name}")
    print("="*70)
    print(f"Path: {video_path}")
    print(f"Exists: {video_path.exists()}")
    print(f"Size: {video_path.stat().st_size / (1024*1024):.2f} MB")
    print()
    
    # Check if recognized as video
    if is_video_file(video_path):
        print("✓ Recognized as video file")
    else:
        print("✗ Not recognized as video file")
        return
    
    print("\n" + "-"*70)
    print("Testing ffprobe extraction:")
    print("-"*70)
    ffprobe_data = extract_video_metadata_ffprobe(video_path)
    if ffprobe_data:
        print("✓ ffprobe extraction successful")
        for key, value in ffprobe_data.items():
            print(f"  {key}: {value}")
    else:
        print("✗ ffprobe extraction failed (ffmpeg may not be installed)")
    
    print("\n" + "-"*70)
    print("Testing exiftool extraction:")
    print("-"*70)
    exiftool_data = extract_video_metadata_exiftool(video_path)
    if exiftool_data:
        print("✓ exiftool extraction successful")
        for key, value in exiftool_data.items():
            print(f"  {key}: {value}")
    else:
        print("✗ exiftool extraction failed (exiftool may not be installed)")
    
    print("\n" + "-"*70)
    print("Combined metadata (with fallback):")
    print("-"*70)
    metadata = get_video_metadata(video_path)
    if metadata:
        print("✓ Successfully extracted metadata:")
        for key, value in metadata.items():
            print(f"  {key}: {value}")
    else:
        print("✗ No metadata extracted")
        print("   Make sure ffmpeg or exiftool is installed:")
        print("   brew install ffmpeg exiftool")
    
    print("\n" + "-"*70)
    print("GPS Coordinates:")
    print("-"*70)
    lat, lon = get_video_gps(video_path)
    if lat and lon:
        print(f"✓ GPS: {lat:.6f}, {lon:.6f}")
        print(f"  Google Maps: https://www.google.com/maps?q={lat},{lon}")
    else:
        print("✗ No GPS coordinates found")
    
    print("\n" + "-"*70)
    print("Creation Date:")
    print("-"*70)
    date_str = get_video_date(video_path)
    if date_str:
        print(f"✓ Date: {date_str}")
    else:
        print("✗ No date found")
    
    print("\n" + "="*70)
    print()


def check_tools():
    """Check if required tools are installed."""
    import subprocess
    
    print("="*70)
    print("Checking Required Tools")
    print("="*70)
    
    # Check ffprobe
    try:
        result = subprocess.run(['ffprobe', '-version'], 
                              capture_output=True, text=True, timeout=2)
        if result.returncode == 0:
            version_line = result.stdout.split('\n')[0]
            print(f"✓ ffprobe: {version_line}")
        else:
            print("✗ ffprobe: Found but returned error")
    except FileNotFoundError:
        print("✗ ffprobe: Not installed")
        print("   Install with: brew install ffmpeg")
    except Exception as e:
        print(f"✗ ffprobe: Error checking - {e}")
    
    # Check exiftool
    try:
        result = subprocess.run(['exiftool', '-ver'], 
                              capture_output=True, text=True, timeout=2)
        if result.returncode == 0:
            version = result.stdout.strip()
            print(f"✓ exiftool: Version {version}")
        else:
            print("✗ exiftool: Found but returned error")
    except FileNotFoundError:
        print("✗ exiftool: Not installed")
        print("   Install with: brew install exiftool")
    except Exception as e:
        print(f"✗ exiftool: Error checking - {e}")
    
    print("="*70)
    print()


def main():
    """Main test function."""
    print("\n")
    print("╔" + "="*68 + "╗")
    print("║" + " "*15 + "VIDEO METADATA EXTRACTION TEST" + " "*23 + "║")
    print("╚" + "="*68 + "╝")
    print()
    
    # Check tools first
    check_tools()
    
    # Test with provided video path or sample
    if len(sys.argv) > 1:
        video_path = sys.argv[1]
    else:
        # Use sample video from North_east
        video_path = "/Volumes/Seagate_hdd/North_east/Day_17_29_03_Mechuka/Drone/DJI_20260329110355_0090_D.MP4"
        print(f"No video path provided. Using sample:")
        print(f"  {video_path}")
        print()
    
    if not Path(video_path).exists():
        print(f"✗ Video file not found: {video_path}")
        print()
        print("Usage:")
        print(f"  python3 {Path(__file__).name} <path_to_video>")
        print()
        print("Example:")
        print(f"  python3 {Path(__file__).name} '/Volumes/Seagate_hdd/North_east/Day_17_29_03_Mechuka/Drone/DJI_20260329110355_0090_D.MP4'")
        return 1
    
    test_video_file(video_path)
    
    return 0


if __name__ == '__main__':
    sys.exit(main())
