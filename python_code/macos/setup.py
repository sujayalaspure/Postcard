"""
Setup script for creating a macOS application bundle using py2app.

Run from python_code/ (macos/build_app.sh does this for you):
    python macos/setup.py py2app
"""

from setuptools import setup

import glob

APP = ['macos/app_launcher.py']
DATA_FILES = [
    ('templates', sorted(glob.glob('templates/*.html'))),
    ('lib', sorted(glob.glob('lib/*.py'))),
]

OPTIONS = {
    'argv_emulation': False,
    'packages': [
        'flask',
        'PIL',
        'pillow_heif',
        'geopy',
        'folium',
        'numpy',
        'jinja2',
        'werkzeug',
        'click',
        'blinker',
        'itsdangerous',
        'branca',
        'certifi',
        'charset_normalizer',
        'idna',
        'urllib3',
        'geographiclib',
        'xyzservices',
        'webview',
        'bottle',
        'proxy_tools',
    ],
    'includes': [
        'web_app',
        'lib.cache',
        'lib.clustering',
        'lib.csv_writer',
        'lib.exif_handler',
        'lib.extractor',
        'lib.file_scanner',
        'lib.geocoding',
        'lib.map_builder',
        'lib.merge',
        'lib.metadata',
        'lib.paths',
        'lib.video_handler',
    ],
    'excludes': [
        'tkinter',
        'matplotlib',
        'scipy',
        'pandas',
        'test',
        'tests',
        'setuptools',
        'pip',
        'distutils',
    ],
    'plist': {
        'CFBundleName': 'Travel Location Extractor',
        'CFBundleDisplayName': 'Travel Location Extractor',
        'CFBundleGetInfoString': 'Extract and visualize travel locations from photos',
        'CFBundleIdentifier': 'com.travelextractor.app',
        'CFBundleVersion': '1.0.0',
        'CFBundleShortVersionString': '1.0.0',
        'NSHumanReadableCopyright': '© 2026',
        'LSMinimumSystemVersion': '10.13.0',
    },
    'iconfile': None,  # Add your .icns file path here if you have one
    'site_packages': True,
    'strip': False,
    'no_chdir': True,
}

setup(
    name='Travel Location Extractor',
    app=APP,
    data_files=DATA_FILES,
    options={'py2app': OPTIONS},
    setup_requires=['py2app'],
)
