// Shared cover-photo thumbnails for places and trips (map markers, place panel, trip card,
// Trips panel). Small in-memory cache; offline files show a placeholder.

import AppKit
import QuickLookThumbnailing
import SwiftUI

private actor CoverLimiter {
    private var running = 0
    private let limit: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func acquire() async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeLast().resume() }
    }
}

/// Resumes a continuation at most once, from whichever of completion or timeout comes first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<CGImage?, Never>?
    init(_ cont: CheckedContinuation<CGImage?, Never>) { self.cont = cont }
    func resume(_ value: CGImage?) {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(returning: value)
    }
}

private final class RequestBox: @unchecked Sendable {
    let request: QLThumbnailGenerator.Request
    init(_ request: QLThumbnailGenerator.Request) { self.request = request }
}

@MainActor
public final class CoverImageCache {
    public static let shared = CoverImageCache()

    private let cache = NSCache<NSString, NSImage>()
    private let limiter = CoverLimiter(limit: 4)
    private var inFlight: [String: Task<NSImage?, Never>] = [:]

    private init() {
        cache.countLimit = 600
        cache.totalCostLimit = 128 * 1_024 * 1_024
    }

    private static func bucket(for pixels: Int) -> Int {
        [96, 192, 384, 768].first { $0 >= pixels } ?? 768
    }

    /// Synchronous memory-cache lookup for avoiding placeholder flicker.
    public func cachedImage(for path: String, pixels: Int) -> NSImage? {
        let b = Self.bucket(for: pixels)
        return cache.object(forKey: "\(b)|\(path)" as NSString)
    }

    /// Thumbnail for `path` at roughly `pixels` on the long side (rounded up to a bucket so
    /// different call sites share entries).
    public func image(for path: String, pixels: Int) async -> NSImage? {
        let bucket = Self.bucket(for: pixels)
        let keyStr = "\(bucket)|\(path)"
        let key = keyStr as NSString
        if let hit = cache.object(forKey: key) { return hit }
        if let task = inFlight[keyStr] { return await task.value }
        let start = ContinuousClock.now
        let limiter = self.limiter
        let task = Task<NSImage?, Never> {
            await limiter.acquire()
            if Task.isCancelled { await limiter.release(); return nil }
            // Off the main actor: the file check can stall on a slow or sleeping drive.
            let cgImage = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard FileManager.default.fileExists(atPath: path) else { return nil }
                let box = RequestBox(QLThumbnailGenerator.Request(
                    fileAt: URL(fileURLWithPath: path), size: CGSize(width: bucket, height: bucket),
                    scale: 1, representationTypes: .thumbnail))
                // QuickLook can hang forever on some formats (e.g. Insta360 .insp); a stuck request
                // would hold a limiter slot for good and starve every other cover, so give up after 8 s.
                // Not a task group: that would still wait for a request that ignores cancel.
                return await withCheckedContinuation { (cont: CheckedContinuation<CGImage?, Never>) in
                    let once = ResumeOnce(cont)
                    QLThumbnailGenerator.shared.generateBestRepresentation(for: box.request) { rep, _ in
                        once.resume(rep?.cgImage)
                    }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
                        QLThumbnailGenerator.shared.cancel(box.request)
                        once.resume(nil)
                    }
                }
            }.value
            await limiter.release()
            return cgImage.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        }
        inFlight[keyStr] = task
        let image = await task.value
        inFlight[keyStr] = nil
        PerfLog.recordIfSlow("CoverImageCache.image", since: start, slowMs: 120,
                             detail: "\((path as NSString).lastPathComponent) px=\(bucket)")
        if let image { cache.setObject(image, forKey: key, cost: bucket * bucket * 4) }
        return image
    }
}

/// A cover photo filling its frame (aspect-fill), with a placeholder while loading or offline.
public struct CoverImage<Placeholder: View>: View {
    let path: String
    let pixels: Int
    private let placeholder: (_ failed: Bool) -> Placeholder
    @State private var image: NSImage?
    @State private var failed = false

    public init(path: String, pixels: Int = 192,
                @ViewBuilder placeholder: @escaping (_ failed: Bool) -> Placeholder) {
        self.path = path
        self.pixels = pixels
        self.placeholder = placeholder
    }

    public var body: some View {
        placeholder(image == nil && failed)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .clipped()
            // Overlay keeps the fill-scaled image from inflating layout or hit-test bounds
            // beyond the parent frame, so portrait covers never block buttons above them.
            .contentShape(Rectangle())
        .task(id: path) {
            failed = false
            if let hit = CoverImageCache.shared.cachedImage(for: path, pixels: pixels) {
                image = hit
                return
            }
            image = nil
            let loaded = await CoverImageCache.shared.image(for: path, pixels: pixels)
            if Task.isCancelled { return }
            withAnimation(.easeIn(duration: 0.15)) { image = loaded }
            failed = loaded == nil
        }
    }
}

public extension CoverImage where Placeholder == DefaultCoverPlaceholder {
    init(path: String, pixels: Int = 192) {
        self.init(path: path, pixels: pixels) { failed in
            DefaultCoverPlaceholder(failed: failed)
        }
    }
}

public struct DefaultCoverPlaceholder: View {
    let failed: Bool

    public var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if failed {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
    }
}
