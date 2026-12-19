import AVFoundation
import Foundation
import ImageIO
import TLEModels

/// Reads width / height (orientation applied) without decoding the image.
public enum MediaDimensions {
    /// nil when the file is missing (e.g. drive offline); 0 when it exists but can't be read.
    public static func aspect(path: String, kind: MediaKind) async -> Double? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path)
        switch kind {
        case .photo:
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Double,
                  let h = props[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 else { return 0 }
            let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            return orientation >= 5 ? h / w : w / h
        case .video:
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return 0 }
            let r = size.applying(transform)
            let w = abs(r.width), h = abs(r.height)
            return w > 0 && h > 0 ? Double(w / h) : 0
        }
    }
}
