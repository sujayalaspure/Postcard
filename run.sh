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

# Check if virtual environment exists
if [ -d "location" ]; then
    VENV_PATH="location"
    echo -e "${GREEN}✓${NC} Found virtual environment: ${VENV_PATH}"
elif [ -d "venv" ]; then
    VENV_PATH="venv"
    echo -e "${GREEN}✓${NC} Found virtual environment: ${VENV_PATH}"
else
    echo -e "${RED}✗${NC} No virtual environment found!"
    echo ""
    echo "Please create a virtual environment first:"
    echo "  python3 -m venv venv"
    echo ""
    echo "Or run the setup script:"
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
