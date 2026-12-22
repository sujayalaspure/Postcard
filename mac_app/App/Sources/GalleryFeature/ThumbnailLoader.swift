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
    private let limiter = GenerationLimiter(limit: max(4, min(8, ProcessInfo.processInfo.activeProcessorCount)))
    private let inFlightLock = NSLock()
    private var inFlight: [String: Task<LoadedThumbnail?, Never>] = [:]
    private let directory: URL?

    private init() {
        memory.countLimit = 4_000
        memory.totalCostLimit = 384 * 1_024 * 1_024
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let dir = base?.appendingPathComponent("Postcard/Thumbnails", isDirectory: true)
        if let dir { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        directory = dir
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    static func memoryKeyString(path: String, size: Int64, pixels: Int) -> String {
        "\(pixels)|\(size)|\(path)"
    }

    static func memoryKey(path: String, size: Int64, pixels: Int) -> NSString {
        memoryKeyString(path: path, size: size, pixels: pixels) as NSString
    }

    static func key(path: String, size: Int64, pixels: Int) -> String {
        var hasher = SHA256()
        var s = path
        s.withUTF8 { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        let sep: [UInt8] = [0x7C] // "|"
        hasher.update(data: sep)
        var sizeStr = String(size)
        sizeStr.withUTF8 { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        hasher.update(data: sep)
        var pxStr = String(pixels)
        pxStr.withUTF8 { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        let digest = hasher.finalize()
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
    /// Coalesces concurrent requests for the same key so cell + prefetch never duplicate work.
    public func thumbnail(path: String, size: Int64, pixels: Int) async -> LoadedThumbnail? {
        let keyString = Self.memoryKeyString(path: path, size: size, pixels: pixels)
        let memKey = keyString as NSString
        if let hit = memory.object(forKey: memKey) { return LoadedThumbnail(image: hit) }
        if Task.isCancelled { return nil }

        let task: Task<LoadedThumbnail?, Never> = inFlightLock.withLock {
            if let existing = inFlight[keyString] {
                return existing
            }
            let created = Task.detached(priority: .userInitiated) { [self] () -> LoadedThumbnail? in
                defer {
                    _ = inFlightLock.withLock { inFlight.removeValue(forKey: keyString) }
                }
                let localMemKey = keyString as NSString
                let diskKey = Self.key(path: path, size: size, pixels: pixels)
                // Disk cache (cheap, so it doesn't count against the generation limit).
                if let url = diskURL(diskKey), let image = Self.decodedImage(at: url) {
                    store(image, memKey: localMemKey, pixels: pixels)
                    return LoadedThumbnail(image: image)
                }

                await limiter.acquire()
                if Task.isCancelled { await limiter.release(); return nil }
                let start = ContinuousClock.now
                let cgImage = await generateCGImage(path: path, pixels: pixels)
                await limiter.release()
                PerfLog.recordIfSlow("ThumbnailLoader.generate", since: start, slowMs: 120,
                                     detail: "\((path as NSString).lastPathComponent) px=\(pixels)")
                guard let cgImage else { return nil }
                let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                store(image, memKey: localMemKey, pixels: pixels)
                if let url = diskURL(diskKey) {
                    // Encode JPEG and persist off the critical path so the cell displays immediately.
                    Task.detached(priority: .utility) {
                        let bitmap = NSBitmapImageRep(cgImage: cgImage)
                        if let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
                            try? jpeg.write(to: url, options: .atomic)
                        }
                    }
                }
                return LoadedThumbnail(image: image)
            }
            inFlight[keyString] = created
            return created
        }

        return await task.value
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

    private func generateCGImage(path: String, pixels: Int) async -> CGImage? {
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
        return representation.cgImage
    }
}
