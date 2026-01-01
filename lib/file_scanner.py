"""File system operations and media file scanning."""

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


def collect_media_files(folder_paths):
    """Collect all media files from given folder paths.
    
    Args:
        folder_paths: Single path string or list of path strings
        
    Returns:
        List of Path objects for media files
    """
    # Handle single path or multiple paths
    if isinstance(folder_paths, str):
        folder_paths = [folder_paths]
    
    media_files = []
    for folder_path in folder_paths:
        files = list(Path(folder_path).rglob('*'))
        media_files.extend([
            f for f in files 
            if f.suffix.lower() in SUPPORTED_EXTENSIONS and f.is_file()
        ])
    
    return media_files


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
