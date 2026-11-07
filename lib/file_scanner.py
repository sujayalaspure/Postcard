"""File system operations and media file scanning."""

import os
from pathlib import Path


# Supported photo formats
PHOTO_EXTENSIONS = {
    '.jpg', '.jpeg', '.png', '.heic', '.heif', 
    '.tiff', '.tif', '.dng', '.cr2', '.nef', '.arw'
}

# Supported video formats
VIDEO_EXTENSIONS = {
    '.mp4', '.mov', '.m4v', '.avi', '.mkv', 
    '.wmv', '.flv', '.webm', '.3gp', '.mts'
}

# All supported media extensions
SUPPORTED_EXTENSIONS = PHOTO_EXTENSIONS | VIDEO_EXTENSIONS


def _is_junk(name):
    """macOS AppleDouble (._*), hidden files and other non-media clutter."""
    return name.startswith('.') or name.startswith('~')


def _walk(root, out, seen_dirs):
    """Iterative scandir walk (much faster than rglob + per-file stat)."""
    stack = [root]
    while stack:
        current = stack.pop()
        try:
            real = os.path.realpath(current)
            if real in seen_dirs:  # guard against symlink loops / duplicate roots
                continue
            seen_dirs.add(real)
            with os.scandir(current) as it:
                for entry in it:
                    name = entry.name
                    if _is_junk(name):
                        continue
                    try:
                        if entry.is_dir(follow_symlinks=False):
                            if not name.endswith(('.photoslibrary', '.app')):
                                stack.append(entry.path)
                        elif entry.is_file() and os.path.splitext(name)[1].lower() in SUPPORTED_EXTENSIONS:
                            out.append(Path(entry.path))
                    except OSError:
                        continue
        except OSError:
            continue


def collect_media_files(folder_paths):
    """Collect all media files from given folder paths.

    Skips macOS ``._*`` resource-fork files (thousands of them on exFAT
    drives), hidden files/folders and duplicates when roots overlap.

    Args:
        folder_paths: Single path string or list of path strings

    Returns:
        Sorted list of unique Path objects for media files
    """
    if isinstance(folder_paths, (str, Path)):
        folder_paths = [folder_paths]

    media_files = []
    seen_dirs = set()
    for folder_path in folder_paths:
        _walk(str(folder_path), media_files, seen_dirs)

    return sorted(set(media_files))


def validate_paths(folder_paths):
    """Validate and clean folder paths.
    
    Args:
        folder_paths: Single path string or list of path strings
        
    Returns:
        List of validated path strings
    """
    # Handle single path or multiple paths
    if isinstance(folder_paths, str):
        folder_paths = [folder_paths]
    
    validated_paths = []
    
    for folder_path in folder_paths:
        # Remove quotes if present
        folder_path = folder_path.strip('"').strip("'")
        path_obj = Path(folder_path)
        
        if not path_obj.exists():
            print(f"Warning: Path does not exist, skipping: {folder_path}")
            continue
        
        if not path_obj.is_dir():
            print(f"Warning: Path is not a directory, skipping: {folder_path}")
            continue
        
        validated_paths.append(str(path_obj))
    
    return validated_paths
