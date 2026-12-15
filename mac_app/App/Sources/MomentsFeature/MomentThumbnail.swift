// Thumbnail of a search hit: the matching video frame (not the clip's first frame), or the photo.

import AppCore
import AppKit
import AVFoundation
import ImageIO
import SwiftUI

public struct MomentThumbnail: View {
    let moment: Moment
    let width: CGFloat
    let height: CGFloat
    @State private var image: NSImage?

    public init(moment: Moment, width: CGFloat = 72, height: CGFloat = 48) {
        self.moment = moment; self.width = width; self.height = height
    }

    public var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Rectangle().fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .clipped()
            } else {
                Image(systemName: moment.isVideo ? "film" : "photo").foregroundStyle(.secondary)
            }
            if moment.isVideo, let t = moment.timeSec {
                Text(Moment.clock(t))
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 3).padding(.vertical, 1)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                    .foregroundStyle(.white)
                    .padding(3)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .task(id: moment.id) { image = await MomentImages.shared.thumbnail(moment, pixels: Int(max(width, height) * 2)) }
    }
}

private actor MomentLimiter {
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

/// Small in-memory cache of frame thumbnails (keyed by file and second).
@MainActor
final class MomentImages {
    static let shared = MomentImages()
    private let cache = NSCache<NSString, NSImage>()
    private let limiter = MomentLimiter(limit: 4)
    private var inFlight: [String: Task<NSImage?, Never>] = [:]

    init() {
        cache.countLimit = 300
        cache.totalCostLimit = 128 * 1_024 * 1_024
    }

    func thumbnail(_ m: Moment, pixels: Int) async -> NSImage? {
        let keyStr = "\(m.path)@\(m.timeSec ?? -1)@\(pixels)"
        let key = keyStr as NSString
        if let hit = cache.object(forKey: key) { return hit }
        if let task = inFlight[keyStr] { return await task.value }
        let path = m.path, time = m.timeSec, isVideo = m.isVideo
        let limiter = self.limiter
        let task = Task<NSImage?, Never> {
            await limiter.acquire()
            if Task.isCancelled { await limiter.release(); return nil }
            let cg = await Task.detached(priority: .userInitiated) { () -> CGImageBox? in
                let url = URL(fileURLWithPath: path)
                guard FileManager.default.fileExists(atPath: path) else { return nil }
                if isVideo {
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: pixels, height: pixels)
                    let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
                    generator.requestedTimeToleranceBefore = tolerance
                    generator.requestedTimeToleranceAfter = tolerance
                    return (try? await generator.image(at: CMTime(seconds: time ?? 0, preferredTimescale: 600)).image).map(CGImageBox.init)
                }
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceCreateThumbnailWithTransform: true,
                          kCGImageSourceThumbnailMaxPixelSize: pixels,
                      ] as CFDictionary) else { return nil }
                return CGImageBox(img)
            }.value
            await limiter.release()
            return cg.map { NSImage(cgImage: $0.image, size: .zero) }
        }
        inFlight[keyStr] = task
        let image = await task.value
        inFlight[keyStr] = nil
        if let image { cache.setObject(image, forKey: key, cost: pixels * pixels * 4) }
        return image
    }
}

struct CGImageBox: @unchecked Sendable {   // CGImage is immutable
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}
