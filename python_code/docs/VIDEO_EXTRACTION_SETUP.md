# Video Metadata Extraction Setup

## Overview
Your application already has full support for extracting GPS coordinates and dates from video files! However, it requires external tools to read video metadata.

## Video Files Found
Found MP4 videos in: `/Volumes/Seagate_hdd/North_east`
- DJI Drone videos (with GPS metadata)
- Action camera videos
- iPhone videos

## Required Tools

### 1. FFmpeg (with ffprobe)
FFmpeg is used for fast video metadata extraction.

**Install on macOS:**
```bash
brew install ffmpeg
```

**Verify installation:**
```bash
ffprobe -version
```

### 2. ExifTool
ExifTool provides detailed metadata extraction as a fallback.

**Install on macOS:**
```bash
brew install exiftool
```

**Verify installation:**
```bash
exiftool -ver
```

## Quick Install (One Command)

```bash
brew install ffmpeg exiftool
```

## How It Works

Once installed, the application automatically:
1. Tries `ffprobe` first (faster)
2. Falls back to `exiftool` if needed
3. Extracts:
   - GPS coordinates (latitude/longitude)
   - Creation date/time
   - Camera make/model
   - Other metadata

## Testing Video Extraction

After installation, test with a sample video:

```bash
# Test with ffprobe
ffprobe -v quiet -print_format json -show_format -show_streams "/Volumes/Seagate_hdd/North_east/Day_17_29_03_Mechuka/Drone/DJI_20260329110355_0090_D.MP4"

# Test with exiftool
exiftool -json "/Volumes/Seagate_hdd/North_east/Day_17_29_03_Mechuka/Drone/DJI_20260329110355_0090_D.MP4"
```

## Run Extraction

Once tools are installed, simply run your app:

```bash
./run.sh
```

Then in the web interface:
1. Click "Extract Locations"
2. Select `/Volumes/Seagate_hdd/North_east`
3. The app will process both photos AND videos
4. Videos will appear on the map with 🎥 icon

## Supported Video Formats

- `.mp4` - MPEG-4 Video
- `.mov` - QuickTime Movie
- `.m4v` - iTunes Video
- `.avi` - Audio Video Interleave
- `.mkv` - Matroska Video
- `.wmv` - Windows Media Video
- `.flv` - Flash Video
- `.webm` - WebM Video
- `.3gp` - 3GPP Multimedia
- `.mts` - AVCHD Video

## Current Status

✅ **Video support code** - Already implemented  
✅ **Video file detection** - Working  
✅ **GPS extraction from videos** - Code ready  
✅ **Date extraction from videos** - Code ready  
✅ **Video display in lightbox** - Implemented  
❌ **ffmpeg/exiftool** - Need to install  

## After Installation

The application will show:
- Video files with 🎥 icon
- Clickable video markers on map
- Playable videos in lightbox
- Video metadata in sidebar
- File size and location info
