// Shared cover-photo thumbnails for places and trips (map markers, place panel, trip card,
// Trips panel). Small in-memory cache; offline files show a placeholder.

import AppKit
import QuickLookThumbnailing
import SwiftUI

@MainActor
public final class CoverImageCache {
    public static let shared = CoverImageCache()

    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: [String: Task<NSImage?, Never>] = [:]

    private init() { cache.countLimit = 600 }

    /// Thumbnail for `path` at roughly `pixels` on the long side (rounded up to a bucket so
    /// different call sites share entries).
    public func image(for path: String, pixels: Int) async -> NSImage? {
        let bucket = [96, 192, 384, 768].first { $0 >= pixels } ?? 768
        let key = "\(bucket)|\(path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        if let task = inFlight[key as String] { return await task.value }
        let start = ContinuousClock.now
        let task = Task<NSImage?, Never> {
            // Off the main actor: the file check can stall on a slow or sleeping drive.
            let cgImage = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard FileManager.default.fileExists(atPath: path) else { return nil }
                let request = QLThumbnailGenerator.Request(
                    fileAt: URL(fileURLWithPath: path), size: CGSize(width: bucket, height: bucket),
                    scale: 1, representationTypes: .thumbnail)
                return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
            }.value
            return cgImage.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        }
        inFlight[key as String] = task
        let image = await task.value
        inFlight[key as String] = nil
        PerfLog.recordIfSlow("CoverImageCache.image", since: start, slowMs: 120,
                             detail: "\((path as NSString).lastPathComponent) px=\(bucket)")
        if let image { cache.setObject(image, forKey: key) }
        return image
    }
}

/// A cover photo filling its frame (aspect-fill), with a placeholder while loading or offline.
public struct CoverImage: View {
    let path: String
    let pixels: Int
    @State private var image: NSImage?
    @State private var failed = false

    public init(path: String, pixels: Int = 192) {
        self.path = path
        self.pixels = pixels
    }

    public var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else if failed {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .clipped()
        .task(id: path) {
            image = nil
            failed = false
            let loaded = await CoverImageCache.shared.image(for: path, pixels: pixels)
            withAnimation(.easeIn(duration: 0.15)) { image = loaded }
            failed = loaded == nil
        }
    }
}
