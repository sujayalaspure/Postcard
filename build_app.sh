#!/bin/bash

echo "======================================"
echo "Building macOS Application"
echo "======================================"
echo ""

# Activate virtual environment
if [ -d "location/bin" ]; then
    echo "Activating virtual environment..."
    source location/bin/activate
else
    echo "ERROR: Virtual environment not found at location/"
    echo "Please run setup.sh first"
    exit 1
fi

# Clean previous build
echo ""
echo "Cleaning previous builds..."
rm -rf build dist

# Build the app
echo ""
echo "Building application bundle..."
python setup.py py2app

if [ $? -eq 0 ]; then
    echo ""
    echo "======================================"
    echo "Build Complete!"
    echo "======================================"
    echo ""
    echo "Your app is located at:"
    echo "  dist/Travel Location Extractor.app"
    echo ""
    echo "To install:"
    echo "  1. Open Finder and navigate to the dist/ folder"
    echo "  2. Drag 'Travel Location Extractor.app' to /Applications"
    echo ""
    echo "Or run from here:"
    echo "  open 'dist/Travel Location Extractor.app'"
    echo ""
else
    echo ""
    echo "======================================"
    echo "Build Failed"
    echo "======================================"
    echo ""
    echo "Check the error messages above"
    exit 1
fi
