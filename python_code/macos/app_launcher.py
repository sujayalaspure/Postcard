#!/usr/bin/env python3
"""
Main launcher for Travel Location Extractor macOS app.
This script starts the Flask server and displays it in a native window.
"""

import sys
import os
import threading
import time
import traceback
from pathlib import Path

# Set up logging to file for debugging
log_file = Path.home() / 'Library' / 'Logs' / 'TravelLocationExtractor.log'
log_file.parent.mkdir(parents=True, exist_ok=True)

class Logger:
    def __init__(self, filename):
        self.terminal = sys.stdout
        self.log = open(filename, 'a')
    
    def write(self, message):
        self.terminal.write(message)
        self.log.write(message)
        self.log.flush()
    
    def flush(self):
        self.terminal.flush()
        self.log.flush()

sys.stdout = Logger(log_file)
sys.stderr = Logger(log_file)

# Add the app directory to the Python path
if getattr(sys, 'frozen', False):
    # Running in a bundle
    bundle_dir = sys._MEIPASS if hasattr(sys, '_MEIPASS') else os.path.dirname(sys.executable)
    app_dir = Path(bundle_dir).parent / 'Resources'
else:
    # Running in normal Python environment: python_code/ (one level above macos/)
    app_dir = Path(__file__).resolve().parent.parent

sys.path.insert(0, str(app_dir))
os.chdir(str(app_dir))

print(f"App directory: {app_dir}")
print(f"Current directory: {os.getcwd()}")
print(f"Python path: {sys.path[:3]}")
print(f"Logging to: {log_file}")

def start_flask():
    """Start the Flask server in a background thread."""
    try:
        print("Importing Flask app...")
        from web_app import app
        print("Flask app imported successfully")
        print("Starting Flask server on http://127.0.0.1:5000")
        app.run(host='127.0.0.1', port=5000, debug=False, use_reloader=False, threaded=True)
    except Exception as e:
        print(f"ERROR starting Flask: {e}")
        traceback.print_exc()

def main():
    """Launch the Flask app in a native window."""
    try:
        import webview
        
        print("Starting Flask in background thread...")
        # Start Flask in background thread
        flask_thread = threading.Thread(target=start_flask, daemon=True)
        flask_thread.start()
        
        # Wait for Flask to start
        print("Waiting for Flask to start...")
        time.sleep(3)
        
        print("Creating native window...")
        # Create native window
        webview.create_window(
            'Travel Location Extractor',
            'http://127.0.0.1:5000',
            width=1200,
            height=800,
            resizable=True,
            fullscreen=False,
            min_size=(800, 600),
        )
        
        print("Starting webview...")
        # Start the webview (this blocks until window is closed)
        webview.start()
    except Exception as e:
        print(f"ERROR in main: {e}")
        traceback.print_exc()
        import sys
        sys.exit(1)

if __name__ == '__main__':
    main()
