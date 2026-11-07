#!/bin/bash

# Colors for output
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

echo ""
echo -e "${BLUE}========================================${NC}"
echo -e "${BLUE}   Travel Location Extractor Web App   ${NC}"
echo -e "${BLUE}========================================${NC}"
echo ""

# Run from this script's folder (python_code/) so relative paths work
cd "$(dirname "$0")"

# Find a virtual environment here or at the repository root
VENV_PATH=""
for candidate in location venv ../location ../venv; do
    if [ -f "${candidate}/bin/activate" ]; then
        VENV_PATH="${candidate}"
        break
    fi
done

if [ -n "${VENV_PATH}" ]; then
    echo -e "${GREEN}✓${NC} Found virtual environment: ${VENV_PATH}"
else
    echo -e "${RED}✗${NC} No virtual environment found!"
    echo ""
    echo "Please create one first by running:"
    echo "  ./setup.sh"
    echo ""
    exit 1
fi

# Activate virtual environment
echo -e "${BLUE}→${NC} Activating virtual environment..."
source "${VENV_PATH}/bin/activate"

# Check if Flask is installed
if ! python -c "import flask" 2>/dev/null; then
    echo ""
    echo -e "${YELLOW}⚠${NC}  Flask is not installed. Installing dependencies..."
    echo ""
    pip install flask pillow pillow-heif geopy folium numpy
    echo ""
fi

# Check if required packages are installed
echo -e "${BLUE}→${NC} Checking dependencies..."
MISSING_DEPS=()

for package in flask PIL geopy folium; do
    if ! python -c "import ${package}" 2>/dev/null; then
        MISSING_DEPS+=("${package}")
    fi
done

if [ ${#MISSING_DEPS[@]} -ne 0 ]; then
    echo -e "${YELLOW}⚠${NC}  Missing dependencies: ${MISSING_DEPS[*]}"
    echo ""
    echo "Installing missing packages..."
    pip install flask pillow pillow-heif geopy folium numpy
    echo ""
fi

echo -e "${GREEN}✓${NC} All dependencies available"

# Check for video extraction tools
echo ""
echo -e "${BLUE}→${NC} Checking video support tools..."
VIDEO_TOOLS_MISSING=0

if ! command -v ffprobe &> /dev/null; then
    echo -e "${YELLOW}⚠${NC}  ffprobe not found (needed for video metadata)"
    VIDEO_TOOLS_MISSING=1
fi

if ! command -v exiftool &> /dev/null; then
    echo -e "${YELLOW}⚠${NC}  exiftool not found (needed for video metadata)"
    VIDEO_TOOLS_MISSING=1
fi

if [ $VIDEO_TOOLS_MISSING -eq 1 ]; then
    echo ""
    echo -e "${YELLOW}Note:${NC} To extract GPS data from videos, install:"
    echo "  ${GREEN}brew install ffmpeg exiftool${NC}"
    echo ""
    echo "See docs/VIDEO_EXTRACTION_SETUP.md for details"
else
    echo -e "${GREEN}✓${NC} Video support tools available (ffmpeg + exiftool)"
fi
echo ""
echo -e "${BLUE}========================================${NC}"
echo -e "${GREEN}Starting Flask Web Server...${NC}"
echo -e "${BLUE}========================================${NC}"
echo ""
echo -e "🌍 Server will run on: ${GREEN}http://localhost:5001${NC}"
echo -e "🌍 Also accessible at: ${GREEN}http://127.0.0.1:5001${NC}"
echo ""
echo -e "${YELLOW}Press Ctrl+C to stop the server${NC}"
echo ""

# Run the Flask app
python web_app.py
