import AppCore
import AppKit
import CryptoKit
import Foundation
import ImageIO
import QuickLookThumbnailing

/// Wrapper so a decoded thumbnail can cross concurrency domains (NSImage is treated as immutable here).
public struct LoadedThumbnail: @unchecked Sendable {
    public let image: NSImage
}

private final class ThumbnailRequestBox: @unchecked Sendable {
    let request: QLThumbnailGenerator.Request
    init(_ request: QLThumbnailGenerator.Request) { self.request = request }
}

/// Limits how many thumbnails are generated at once. Newest requests run first (LIFO) so the
/// cells currently on screen win over ones the user has already scrolled past.
private actor GenerationLimiter {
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

/// Memory + disk cached thumbnails using QuickLookThumbnailing.
public final class ThumbnailLoader: @unchecked Sendable {
    public static let shared = ThumbnailLoader()

    private let memory = NSCache<NSString, NSImage>()
    private let limiter = GenerationLimiter(limit: 3)
    private let directory: URL?

    private init() {
        memory.countLimit = 2_500
        memory.totalCostLimit = 256 * 1_024 * 1_024
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let dir = base?.appendingPathComponent("Travel Location Extractor/Thumbnails", isDirectory: true)
        if let dir { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        directory = dir
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    static func memoryKey(path: String, size: Int64, pixels: Int) -> NSString {
        "\(pixels)|\(size)|\(path)" as NSString
    }

    static func key(path: String, size: Int64, pixels: Int) -> String {
        let digest = SHA256.hash(data: Data("\(path)|\(size)|\(pixels)".utf8))
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(hexDigits[Int(byte >> 4)])
            bytes.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Synchronous memory-cache lookup, safe to call from a view body or task start.
    public func cachedImage(path: String, size: Int64, pixels: Int) -> NSImage? {
        memory.object(forKey: Self.memoryKey(path: path, size: size, pixels: pixels))
    }

    /// Returns a thumbnail of about `pixels` x `pixels` (aspect-fit), or nil when it can't be made
    /// (file missing, unsupported, or the task was cancelled).
    public func thumbnail(path: String, size: Int64, pixels: Int) async -> LoadedThumbnail? {
        let memKey = Self.memoryKey(path: path, size: size, pixels: pixels)
        if let hit = memory.object(forKey: memKey) { return LoadedThumbnail(image: hit) }
        if Task.isCancelled { return nil }

        let diskKey = Self.key(path: path, size: size, pixels: pixels)
        // Disk cache (cheap, so it doesn't count against the generation limit).
        if let url = diskURL(diskKey), let image = Self.decodedImage(at: url) {
            store(image, memKey: memKey, pixels: pixels)
            return LoadedThumbnail(image: image)
        }

        await limiter.acquire()
        if Task.isCancelled { await limiter.release(); return nil }
        let start = ContinuousClock.now
        let generated = await generate(path: path, pixels: pixels)
        await limiter.release()
        PerfLog.recordIfSlow("ThumbnailLoader.generate", since: start, slowMs: 120,
                             detail: "\((path as NSString).lastPathComponent) px=\(pixels)")
        guard let (image, jpeg) = generated else { return nil }
        store(image, memKey: memKey, pixels: pixels)
        if let url = diskURL(diskKey) {
            Task.detached(priority: .utility) { try? jpeg.write(to: url, options: .atomic) }
        }
        return LoadedThumbnail(image: image)
    }

    private func store(_ image: NSImage, memKey: NSString, pixels: Int) {
        memory.setObject(image, forKey: memKey, cost: pixels * pixels * 4)
    }

    /// Decodes the JPEG now, off the main thread. `NSImage(data:)` decodes lazily on first draw,
    /// which put ~0.9 ms per cell on the main thread while scrolling.
    private static func decodedImage(at url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    private func diskURL(_ key: String) -> URL? {
        directory?.appendingPathComponent(key + ".jpg")
    }

    private func generate(path: String, pixels: Int) async -> (NSImage, Data)? {
        let box = ThumbnailRequestBox(QLThumbnailGenerator.Request(
            fileAt: URL(fileURLWithPath: path),
            size: CGSize(width: pixels, height: pixels),
            scale: 1,
            representationTypes: .thumbnail))
        box.request.iconMode = false
        guard let representation = try? await withTaskCancellationHandler(
            operation: { try await QLThumbnailGenerator.shared.generateBestRepresentation(for: box.request) },
            onCancel: { QLThumbnailGenerator.shared.cancel(box.request) }
        ) else { return nil }
        let cgImage = representation.cgImage
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        return (image, jpeg)
    }
}
