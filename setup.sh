#!/bin/bash

echo "======================================"
echo "Setting up Travel Location Extractor"
echo "======================================"
echo ""

# Create virtual environment if it doesn't exist
if [ ! -d "venv" ]; then
    echo "Creating virtual environment..."
    python3 -m venv venv
    echo "✓ Virtual environment created"
else
    echo "✓ Virtual environment already exists"
fi

echo ""
echo "Activating virtual environment..."
source venv/bin/activate

echo "Installing required packages..."
pip install --upgrade pip
pip install Pillow geopy

echo ""
echo "======================================"
echo "Setup complete!"
echo "======================================"
echo ""
echo "To run the script:"
echo "  source venv/bin/activate"
echo "  python extract_travel_locations.py"
echo ""
echo "Or use the run script:"
echo "  ./run.sh"
echo ""
