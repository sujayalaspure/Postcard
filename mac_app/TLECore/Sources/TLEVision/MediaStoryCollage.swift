// Builds compact labeled storyboard collages for videos (2x2 to 3x3) or resized key images
// for photos, keeping dimensions bounded for local VLM inference on 18 GB Macs.

import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import TLEModels

public struct MediaStoryCollageOptions: Sendable, Hashable {
    public var maxFrames: Int = 9
    public var tileMaxDimension: Int = 448
    public var photoMaxPixelSize: Int = 896

    public init(maxFrames: Int = 9, tileMaxDimension: Int = 448, photoMaxPixelSize: Int = 896) {
        self.maxFrames = maxFrames
        self.tileMaxDimension = tileMaxDimension
        self.photoMaxPixelSize = photoMaxPixelSize
    }
}

public struct MediaStoryCollage: Sendable {
    public var options: MediaStoryCollageOptions

    public init(options: MediaStoryCollageOptions = MediaStoryCollageOptions()) {
        self.options = options
    }

    public func buildCollage(for file: MediaFile, preferredTimestamps: [Double] = []) async throws -> CGImage {
        switch file.kind {
        case .photo:
            var samplerOpts = FrameSamplerOptions()
            samplerOpts.maxPixelSize = options.photoMaxPixelSize
            return try FrameSampler(options: samplerOpts).photoFrame(file.url).image
        case .video:
            let frames = try await sampleVideoFrames(for: file.url, preferredTimestamps: preferredTimestamps)
            return try Self.renderGrid(frames: frames, tileMaxDimension: options.tileMaxDimension)
        }
    }

    private func sampleVideoFrames(for url: URL, preferredTimestamps: [Double]) async throws -> [SampledFrame] {
        let asset = AVURLAsset(url: url)
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw FrameSamplerError.noVideoTrack
        }
        let duration = try await asset.load(.duration).seconds
        let times: [Double]
        if !preferredTimestamps.isEmpty {
            times = Self.selectTimestamps(from: preferredTimestamps, maxCount: options.maxFrames)
        } else {
            times = FrameSampler.sampleTimes(
                duration: duration,
                interval: max(1.0, (duration.isFinite && duration > 0) ? duration / Double(max(1, options.maxFrames)) : 1.0),
                maxFrames: options.maxFrames
            )
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: options.tileMaxDimension, height: options.tileMaxDimension)
        let tolerance = CMTime(seconds: 0.75, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var sampled: [SampledFrame] = []
        let requested = times.map { CMTime(seconds: $0, preferredTimescale: 600) }
        for await result in generator.images(for: requested) {
            try Task.checkCancellation()
            if let image = try? result.image {
                let actual = (try? result.actualTime.seconds) ?? result.requestedTime.seconds
                let t = actual.isFinite ? actual : result.requestedTime.seconds
                sampled.append(SampledFrame(timeSec: t, image: image))
            }
        }
        guard !sampled.isEmpty else { throw FrameSamplerError.noFrames }
        return sampled
    }

    /// Evenly selects up to `maxCount` sorted timestamps from a larger list.
    public static func selectTimestamps(from timestamps: [Double], maxCount: Int) -> [Double] {
        let valid = timestamps.filter { $0.isFinite && $0 >= 0 }.sorted()
        guard maxCount > 0, !valid.isEmpty else { return [] }
        guard valid.count > maxCount else { return valid }
        if maxCount == 1 { return [valid[valid.count / 2]] }
        var out: [Double] = []
        out.reserveCapacity(maxCount)
        let lastIdx = valid.count - 1
        for i in 0..<maxCount {
            let idx = (i * lastIdx) / (maxCount - 1)
            out.append(valid[idx])
        }
        return out
    }

    public static func formatTimestamp(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        let h = s / 3600
        let m = (s % 3600) / 60
        let rem = s % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, rem)
        }
        return String(format: "%d:%02d", m, rem)
    }

    /// Renders `frames` into a bounded storyboard collage (single resized frame for 1, 2x2 up to 4,
    /// 3xN up to 9) with timestamp captions in each cell.
    public static func renderGrid(frames: [SampledFrame], tileMaxDimension: Int = 448) throws -> CGImage {
        let clamped = Array(frames.prefix(9))
        guard !clamped.isEmpty else { throw FrameSamplerError.noFrames }

        let count = clamped.count
        let cols: Int
        switch count {
        case 1: cols = 1
        case 2...4: cols = 2
        default: cols = 3
        }
        let rows = (count + cols - 1) / cols

        let maxCellWidth = max(64, tileMaxDimension)
        let aspectRatios = clamped.map { f -> CGFloat in
            let w = max(1, f.image.width)
            let h = max(1, f.image.height)
            return CGFloat(w) / CGFloat(h)
        }
        let avgAspect = max(0.5, min(2.0, aspectRatios.reduce(0, +) / CGFloat(aspectRatios.count)))
        let cellWidth: Int
        let cellHeight: Int
        if avgAspect >= 1.0 {
            cellWidth = maxCellWidth
            cellHeight = max(64, Int((CGFloat(maxCellWidth) / avgAspect).rounded()))
        } else {
            cellHeight = maxCellWidth
            cellWidth = max(64, Int((CGFloat(maxCellWidth) * avgAspect).rounded()))
        }

        let spacing = count == 1 ? 0 : 8
        let totalWidth = cols * cellWidth + max(0, cols - 1) * spacing
        let totalHeight = rows * cellHeight + max(0, rows - 1) * spacing

        guard let ctx = CGContext(
            data: nil,
            width: totalWidth,
            height: totalHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw FrameSamplerError.unreadableImage
        }

        // Night-inspired neutral backdrop (#2B2545)
        ctx.setFillColor(red: 43.0 / 255.0, green: 37.0 / 255.0, blue: 69.0 / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: totalWidth, height: totalHeight))

        let fontSize = max(12.0, CGFloat(cellHeight) * 0.08)
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)

        for (index, frame) in clamped.enumerated() {
            let col = index % cols
            let rowFromTop = index / cols
            let x = col * (cellWidth + spacing)
            // CoreGraphics origin is bottom-left.
            let y = (rows - 1 - rowFromTop) * (cellHeight + spacing)
            let cellRect = CGRect(x: x, y: y, width: cellWidth, height: cellHeight)

            ctx.saveGState()
            ctx.clip(to: cellRect)
            ctx.setFillColor(red: 0.08, green: 0.08, blue: 0.1, alpha: 1.0)
            ctx.fill(cellRect)

            let imgW = CGFloat(max(1, frame.image.width))
            let imgH = CGFloat(max(1, frame.image.height))
            let scale = min(CGFloat(cellWidth) / imgW, CGFloat(cellHeight) / imgH)
            let drawW = imgW * scale
            let drawH = imgH * scale
            let drawRect = CGRect(
                x: cellRect.minX + (cellRect.width - drawW) / 2,
                y: cellRect.minY + (cellRect.height - drawH) / 2,
                width: drawW,
                height: drawH
            )
            ctx.draw(frame.image, in: drawRect)

            if let timeSec = frame.timeSec {
                let caption = formatTimestamp(timeSec)
                let attrs: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 248.0 / 255.0, blue: 236.0 / 255.0, alpha: 1),
                ]
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: caption, attributes: attrs))
                let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
                let padX: CGFloat = 6
                let padY: CGFloat = 3
                let pillRect = CGRect(
                    x: cellRect.minX + 6,
                    y: cellRect.minY + 6,
                    width: bounds.width + padX * 2,
                    height: bounds.height + padY * 2
                )
                ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 0.7)
                ctx.fill(pillRect)
                ctx.textPosition = CGPoint(x: pillRect.minX + padX, y: pillRect.minY + padY - bounds.minY)
                CTLineDraw(line, ctx)
            }
            ctx.restoreGState()
        }

        guard let output = ctx.makeImage() else {
            throw FrameSamplerError.unreadableImage
        }
        return output
    }
}
