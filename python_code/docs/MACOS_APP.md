# Building macOS Application

Your Travel Location Extractor is now configured to build as a native macOS application using py2app.

## Build the App

Run the build script:

```bash
./macos/build_app.sh
```

Or manually:

```bash
source location/bin/activate
python macos/setup.py py2app --bdist-base macos/build --dist-dir macos/dist
```

## What Gets Created

- **`macos/dist/Travel Location Extractor.app`** - Your standalone macOS application

## Installation

After building, you can:

1. **Run directly:**
   ```bash
   open "macos/dist/Travel Location Extractor.app"
   ```

2. **Install to Applications:**
   - Open Finder → Navigate to `python_code/macos/dist/`
   - Drag `Travel Location Extractor.app` to `/Applications`

3. **Launch from Applications folder**

## How It Works

The app:
- ✅ Bundles Python runtime (users don't need Python installed)
- ✅ Includes all dependencies (Flask, Pillow, geopy, folium, etc.)
- ✅ Packages templates and libraries
- ✅ Auto-launches Flask server on port 5000
- ✅ Opens browser automatically
- ✅ Native macOS .app bundle

## App Structure

```
Travel Location Extractor.app/
├── Contents/
    ├── MacOS/
    │   └── app_launcher (executable)
    ├── Resources/
    │   ├── lib/python3.12/
    │   ├── templates/
    │   ├── lib/ (your code)
    │   └── web_app.py
    └── Info.plist
```

## File Size

The app will be ~200-300 MB because it includes:
- Python 3.12 runtime
- All Python packages
- Your application code

## Troubleshooting

### Build Errors

If build fails, check:
- Virtual environment is activated
- All dependencies are installed
- No syntax errors in Python files

### Runtime Errors

If app crashes on launch:
- Check Console.app for error messages
- Look for missing dependencies
- Verify file paths are relative, not absolute

### Code Signing (Optional)

To distribute the app, you'll need to code sign it:

```bash
codesign --deep --force --sign - "macos/dist/Travel Location Extractor.app"
```

For App Store or wider distribution, use a Developer ID certificate.

## Development Workflow

1. Make changes to your Python code
2. Run `./macos/build_app.sh` to rebuild
3. Test the new app
4. Repeat

## Customization

### Add an Icon

1. Create a `.icns` file (512x512 icon)
2. Update `macos/setup.py`:
   ```python
   'iconfile': 'icon.icns'
   ```

### Change App Name

Edit `macos/setup.py`:
```python
'CFBundleDisplayName': 'Your App Name',
```

### Adjust Permissions

For camera/location access, add to `plist` in `macos/setup.py`:
```python
'NSPhotoLibraryUsageDescription': 'Access photos to extract location data',
'NSLocationWhenInUseUsageDescription': 'Show your locations on map',
```

## Notes

- The app runs a local Flask server (localhost:5000)
- Data is stored in user's home directory
- First launch may be slow (30-60 seconds)
- Subsequent launches are faster
- Users can access the app like any native macOS application
