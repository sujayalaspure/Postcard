import Foundation
import TLEModels
#if canImport(Darwin)
import Darwin
#endif

/// Result of walking one or more folders.
public struct FolderScanResult: Sendable, Equatable {
    /// Media files, sorted by path, with size / mtime / kind filled in.
    public var files: [MediaFile]
    /// Non-media files that were skipped, counted by lowercase extension (no dot; "" for none).
    /// Junk names (".", "~" prefixes) are not counted.
    public var skippedByExtension: [String: Int]
}

/// Recursive media-file discovery (port of `python_code/lib/file_scanner.py`).
public enum FolderScanner {
    public static let photoExtensions: Set<String> =
        ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "dng", "insp", "gif", "bmp"]
    public static let videoExtensions: Set<String> =
        ["mov", "mp4", "m4v", "3gp", "mts", "insv"]
    public static let supportedExtensions: Set<String> = photoExtensions.union(videoExtensions)
    /// Sidecar / thumbnail files: never media, even if a future extension set grows.
    public static let sidecarExtensions: Set<String> = ["aae", "lrf", "thm", "srt"]
    /// Directory suffixes that are never descended into.
    public static let skippedDirectorySuffixes: [String] = [".photoslibrary", ".app"]

    /// Walks `roots`. Names starting with "." or "~" are skipped, bundles are not entered,
    /// and overlapping roots / symlink loops are de-duplicated by resolved directory path.
    /// Checks `Task.isCancelled` once per directory and throws `CancellationError`.
    public static func scan(roots: [String]) throws -> FolderScanResult {
        var files: [MediaFile] = []
        var seenFiles = Set<String>()
        var seenDirs = Set<String>()
        var skipped: [String: Int] = [:]

        for root in roots {
            let rootPath = PathNormalizer.normalize(root)
            var stack = [rootPath]
            while let current = stack.popLast() {
                try Task.checkCancellation()
                guard let real = realPath(current), !seenDirs.contains(real) else { continue }
                seenDirs.insert(real)
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: current) else { continue }
                for name in names {
                    if name.hasPrefix(".") || name.hasPrefix("~") { continue }
                    let path = current == "/" ? "/" + name : current + "/" + name
                    var st = stat()
                    guard lstat(path, &st) == 0 else { continue }
                    var mode = st.st_mode & S_IFMT
                    if mode == S_IFLNK {          // symlinked files count, symlinked dirs don't
                        guard stat(path, &st) == 0 else { continue }
                        mode = st.st_mode & S_IFMT
                        if mode != S_IFREG { continue }
                    }
                    if mode == S_IFDIR {
                        let lower = name.lowercased()
                        if !skippedDirectorySuffixes.contains(where: { lower.hasSuffix($0) }) {
                            stack.append(path)
                        }
                        continue
                    }
                    guard mode == S_IFREG else { continue }
                    let ext = (name as NSString).pathExtension.lowercased()
                    guard supportedExtensions.contains(ext), !sidecarExtensions.contains(ext) else {
                        skipped[ext, default: 0] += 1
                        continue
                    }
                    guard seenFiles.insert(path).inserted else { continue }
                    let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
                    files.append(MediaFile(path: path, size: Int64(st.st_size), mtime: mtime,
                                           kind: photoExtensions.contains(ext) ? .photo : .video))
                }
            }
        }
        files.sort { $0.path < $1.path }
        return FolderScanResult(files: files, skippedByExtension: skipped)
    }

    private static func realPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }
}
