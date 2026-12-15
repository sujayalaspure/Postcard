// Turns a photo or video file into a few small images worth analysing.
//
// Photos: one ImageIO thumbnail (decodes only what is needed, honours EXIF orientation).
// Videos: one frame every `interval` seconds with loose time tolerance, so AVFoundation can
// return the nearest keyframe instead of decoding every frame in between.

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import TLEModels

public struct SampledFrame: @unchecked Sendable {   // CGImage is immutable
    public var timeSec: Double?
    public var image: CGImage
}

public struct FrameSamplerOptions: Sendable, Hashable {
    /// Seconds between sampled video frames.
    public var interval: Double = 2
    /// Upper bound per video; long videos are sampled more sparsely to stay under it.
    public var maxFramesPerVideo = 300
    /// Longest side of the decoded image; the model input is 256, a bit more keeps center crops sharp.
    public var maxPixelSize = 384

    public init() {}
}

public enum FrameSamplerError: Error, Sendable, CustomStringConvertible {
    case unreadableImage
    case noVideoTrack
    case noFrames

    public var description: String {
        switch self {
        case .unreadableImage: "could not decode image"
        case .noVideoTrack: "no video track"
        case .noFrames: "no frames could be decoded"
        }
    }
}

public struct FrameSampler: Sendable {
    public var options: FrameSamplerOptions

    public init(options: FrameSamplerOptions = FrameSamplerOptions()) {
        self.options = options
    }

    public func frames(for file: MediaFile) async throws -> [SampledFrame] {
        var out: [SampledFrame] = []
        try await streamFrames(for: file) { frame in
            out.append(frame)
        }
        return out
    }

    /// Streams sampled frames one by one so callers (like `MediaAnalyzer`) can embed and drop
    /// duplicates without retaining up to 300 decoded `CGImage`s in RAM.
    public func streamFrames(for file: MediaFile, onFrame: (SampledFrame) throws -> Void) async throws {
        switch file.kind {
        case .photo:
            try onFrame(try photoFrame(file.url))
        case .video:
            try await streamVideoFrames(file.url, onFrame: onFrame)
        }
    }

    func photoFrame(_ url: URL) throws -> SampledFrame {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: options.maxPixelSize,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else {
            throw FrameSamplerError.unreadableImage
        }
        return SampledFrame(timeSec: nil, image: image)
    }

    func videoFrames(_ url: URL) async throws -> [SampledFrame] {
        var frames: [SampledFrame] = []
        try await streamVideoFrames(url) { frames.append($0) }
        return frames
    }

    func streamVideoFrames(_ url: URL, onFrame: (SampledFrame) throws -> Void) async throws {
        let asset = AVURLAsset(url: url)
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else { throw FrameSamplerError.noVideoTrack }
        let duration = try await asset.load(.duration).seconds
        let times = Self.sampleTimes(duration: duration, interval: options.interval, maxFrames: options.maxFramesPerVideo)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: options.maxPixelSize, height: options.maxPixelSize)
        let tolerance = CMTime(seconds: min(1, options.interval / 2), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var emitted = 0
        let requested = times.map { CMTime(seconds: $0, preferredTimescale: 600) }
        for await result in generator.images(for: requested) {
            try Task.checkCancellation()
            if let image = try? result.image {
                let actual = (try? result.actualTime.seconds) ?? result.requestedTime.seconds
                let t = actual.isFinite ? actual : result.requestedTime.seconds
                try onFrame(SampledFrame(timeSec: t, image: image))
                emitted += 1
            }
        }
        guard emitted > 0 else { throw FrameSamplerError.noFrames }
    }

    /// Evenly spaced times, starting half an interval in (skips black first frames), at least one
    /// frame for any video, and never more than `maxFrames`.
    static func sampleTimes(duration: Double, interval: Double, maxFrames: Int) -> [Double] {
        guard duration.isFinite, duration > 0 else { return [0] }
        let step = max(interval, duration / Double(max(maxFrames, 1)))
        var times: [Double] = []
        var t = min(step / 2, duration / 2)
        while t < duration && times.count < maxFrames {
            times.append(t)
            t += step
        }
        return times.isEmpty ? [duration / 2] : times
    }
}
