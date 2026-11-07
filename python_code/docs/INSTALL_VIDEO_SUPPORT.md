# Video Support Installation Guide

The Year Recap application now supports extracting location data from videos! However, video support requires additional tools to be installed.

## Quick Install (macOS)

```bash
# Install ffmpeg (includes ffprobe for video metadata)
brew install ffmpeg

# Optional: Install exiftool for more comprehensive video metadata
brew install exiftool
```

## Quick Install (Linux - Ubuntu/Debian)

```bash
# Install ffmpeg
sudo apt-get update
sudo apt-get install ffmpeg

# Optional: Install exiftool
sudo apt-get install libimage-exiftool-perl
```

## Quick Install (Windows)

### Option 1: Using Chocolatey
```powershell
# Install ffmpeg
choco install ffmpeg

# Optional: Install exiftool
choco install exiftool
```

### Option 2: Manual Installation
1. Download ffmpeg from https://ffmpeg.org/download.html
2. Extract and add to PATH
3. (Optional) Download exiftool from https://exiftool.org/

## Verify Installation

```bash
# Check ffprobe (part of ffmpeg)
ffprobe -version

# Check exiftool (optional)
exiftool -ver
```

## Supported Video Formats

Once installed, the application will support:
- `.mp4` (MPEG-4)
- `.mov` (QuickTime)
- `.m4v` (iTunes Video)
- `.avi` (Audio Video Interleave)
- `.mkv` (Matroska)
- `.wmv` (Windows Media Video)
- `.flv` (Flash Video)
- `.webm` (WebM)
- `.3gp` (3GPP)
- `.mts` (AVCHD)

## How It Works

### With ffprobe only:
- Extracts creation date from video metadata
- Extracts GPS coordinates if embedded in video file
- Fast and lightweight

### With exiftool (recommended):
- More comprehensive metadata extraction
- Better GPS coordinate detection
- Supports more video formats and metadata standards
- Falls back to ffprobe if exiftool is not available

## Usage

No code changes needed! Simply:

1. Install the tools above
2. Run the application as usual
3. Point it to folders containing both photos and videos
4. The app will automatically detect and process both media types

## Troubleshooting

### "Video support not available" warning

If you see this warning, it means:
- Neither ffmpeg nor exiftool is installed
- The tools are not in your system PATH

**Solution:** Install ffmpeg and/or exiftool and ensure they're in your PATH.

### Videos are being skipped

Possible reasons:
1. The video format is not supported
2. The video doesn't contain GPS metadata (not all videos have location data)
3. The video file is corrupted

**Check:** Run `ffprobe yourfile.mp4` to see if metadata is readable.

### No GPS data in videos

Many cameras and phones don't embed GPS data in videos by default. Check your device settings:

**iPhone/iPad:**
- Settings → Privacy & Security → Location Services → Camera → "While Using"

**Android:**
- Camera app → Settings → Save location / Geotag photos/videos

## Performance Notes

- Video processing is slightly slower than photo processing
- First run will be slower as metadata is extracted
- Subsequent runs use cached metadata for faster performance
- Large video files (>1GB) may take longer to process

## Need Help?

If you encounter issues:
1. Verify installation: `ffprobe -version` and `exiftool -ver`
2. Check cache clearing if having issues: Use "Clear Photo Cache" in the web UI
3. Test with a single video file first before bulk processing
