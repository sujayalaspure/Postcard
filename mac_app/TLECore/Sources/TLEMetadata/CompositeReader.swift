import Foundation
import TLEModels

/// Dispatches to `PhotoReader` or `VideoReader` by file extension (falling back to `MediaFile.kind`).
public struct CompositeReader: MetadataReader {
    public static let photoExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "dng", "insp", "gif", "bmp"]
    public static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "3gp", "mts"]

    private let photos = PhotoReader()
    private let videos = VideoReader()

    public init() {}

    public func read(_ file: MediaFile) async -> ExtractedMetadata {
        let ext = file.fileExtension
        let kind: MediaKind
        if Self.videoExtensions.contains(ext) { kind = .video }
        else if Self.photoExtensions.contains(ext) { kind = .photo }
        else { kind = file.kind }
        switch kind {
        case .photo: return await photos.read(file)
        case .video: return await videos.read(file)
        }
    }
}
