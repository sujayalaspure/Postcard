# Video Support Implementation Summary

## ✅ What Was Added

### 1. **Video File Support**
- Added support for 10 common video formats:
  - `.mp4`, `.mov`, `.m4v` (MPEG-4/QuickTime)
  - `.avi`, `.mkv`, `.wmv` (Standard video formats)
  - `.flv`, `.webm`, `.3gp`, `.mts` (Web and mobile formats)

### 2. **New Video Handler Module** (`lib/video_handler.py`)
- `get_video_metadata()` - Extracts GPS and date from videos
- `get_video_gps()` - Gets latitude/longitude coordinates
- `get_video_date()` - Gets creation timestamp
- `is_video_file()` - Checks if file is a video

**Extraction Methods:**
1. **ffprobe** (primary, faster) - Part of ffmpeg
2. **exiftool** (fallback, more comprehensive)

### 3. **Updated File Scanner** (`lib/file_scanner.py`)
- Separated `PHOTO_EXTENSIONS` and `VIDEO_EXTENSIONS`
- Combined into `SUPPORTED_EXTENSIONS` for unified processing
- Now scans for both photos and videos automatically

### 4. **Enhanced Extractor** (`lib/extractor.py`)
- Detects media type (photo vs video)
- Routes to appropriate metadata extractor
- Caches video metadata same as photos
- Stores media type in cache for display purposes

### 5. **Cache Management**
- Videos cached same as photos for fast re-processing
- Cache stores media type for future reference
- Clear cache button now clears both photo and video cache

### 6. **Documentation**
- Created `INSTALL_VIDEO_SUPPORT.md` with installation guides
- Updated `lib/README.md` with video module documentation

## 🔧 How It Works

```
User selects folder
        ↓
File Scanner collects all media (photos + videos)
        ↓
Extractor detects file type
        ↓
    ┌───────┴───────┐
    ↓               ↓
Photo Handler   Video Handler
(PIL/EXIF)     (ffprobe/exiftool)
    ↓               ↓
    └───────┬───────┘
            ↓
    GPS + Date extracted
            ↓
    Clustered by location
            ↓
    Displayed on map
```

## 📋 Requirements for Video Support

### Optional (but recommended):
```bash
# macOS
brew install ffmpeg      # Includes ffprobe
brew install exiftool    # Optional, more comprehensive

# Linux
sudo apt-get install ffmpeg
sudo apt-get install libimage-exiftool-perl

# Windows
choco install ffmpeg
choco install exiftool
```

## ✨ Features

1. **Automatic Detection**: No config needed, just install tools
2. **Graceful Degradation**: Works without video tools (photos only)
3. **Smart Caching**: Videos cached for fast re-processing
4. **Unified Interface**: Same UI for photos and videos
5. **Multiple Extraction Methods**: ffprobe → exiftool fallback

## 🎯 What Gets Extracted from Videos

- **GPS Coordinates**: Latitude/longitude (if embedded)
- **Creation Date**: Timestamp when video was recorded
- **Camera Metadata**: Device info (varies by device)

**Note**: Not all videos have GPS data. Check your device settings to enable location tagging for videos.

## 🚀 Usage

No code changes needed! Simply:

1. Install ffmpeg (recommended) or exiftool
2. Run the application normally
3. Point to folders with photos and/or videos
4. Both will be processed automatically

## 📊 What You'll See

- Videos appear on map just like photos
- Clustered with photos taken at same location
- Same filtering and route drawing capabilities
- Cache management applies to both media types

## ⚠️ Important Notes

### Performance
- Video processing is slightly slower than photos
- First run caches metadata for future speed
- Large videos (>1GB) may take longer

### GPS Data
- Many cameras don't embed GPS in videos by default
- Check device camera settings
- iPhone: Settings → Privacy → Location → Camera
- Android: Camera → Settings → Save location

### Compatibility
- Requires external tools (ffmpeg/exiftool)
- If tools not installed, only photos will be processed
- Warning message shown if video support unavailable

## 🐛 Troubleshooting

### "Video support not available" warning
→ Install ffmpeg: `brew install ffmpeg`

### Videos being skipped
→ Check if video has GPS: `ffprobe yourfile.mp4`
→ Many videos don't have GPS metadata

### Slow processing
→ Normal for first run (extracting metadata)
→ Subsequent runs use cache (much faster)

## 📝 Files Modified

1. `lib/file_scanner.py` - Added video extensions
2. `lib/extractor.py` - Added video detection and processing
3. `lib/video_handler.py` - NEW: Video metadata extraction
4. `lib/README.md` - Updated documentation
5. `INSTALL_VIDEO_SUPPORT.md` - NEW: Installation guide

## 🎉 Result

Your Year Recap app now supports:
- ✅ Photos (JPEG, PNG, HEIC, DNG, etc.)
- ✅ Videos (MP4, MOV, AVI, MKV, etc.)
- ✅ Smart caching for both
- ✅ Unified map visualization
- ✅ Route drawing with both media types
- ✅ Same filtering capabilities
