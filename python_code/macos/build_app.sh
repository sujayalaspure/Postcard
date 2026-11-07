#!/bin/bash

echo "======================================"
echo "Building macOS Application"
echo "======================================"
echo ""

# Run from python_code/ (the folder above this script)
cd "$(dirname "$0")/.."

# Activate virtual environment (python_code/ or repository root)
VENV_PATH=""
for candidate in location venv ../location ../venv; do
    if [ -f "${candidate}/bin/activate" ]; then
        VENV_PATH="${candidate}"
        break
    fi
done
if [ -n "${VENV_PATH}" ]; then
    echo "Activating virtual environment: ${VENV_PATH}"
    source "${VENV_PATH}/bin/activate"
else
    echo "ERROR: Virtual environment not found"
    echo "Please run ./setup.sh first"
    exit 1
fi

# Clean previous build
echo ""
echo "Cleaning previous builds..."
rm -rf macos/build macos/dist

# Build the app
echo ""
echo "Building application bundle..."
python macos/setup.py py2app --bdist-base macos/build --dist-dir macos/dist

if [ $? -eq 0 ]; then
    echo ""
    echo "======================================"
    echo "Build Complete!"
    echo "======================================"
    echo ""
    echo "Your app is located at:"
    echo "  python_code/macos/dist/Travel Location Extractor.app"
    echo ""
    echo "To install:"
    echo "  1. Open Finder and navigate to python_code/macos/dist/"
    echo "  2. Drag 'Travel Location Extractor.app' to /Applications"
    echo ""
    echo "Or run from here:"
    echo "  open 'python_code/macos/dist/Travel Location Extractor.app'"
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
