// Ambient sound classification for video clips using AVAssetReader + Apple SoundAnalysis.
// Built into macOS; runs on-device without external model downloads.

import AVFoundation
import CoreMedia
import Foundation
import SoundAnalysis
import TLEModels

public struct SoundTagAnalyzer: Sendable {
    public var minConfidence: Float
    public var maxTags: Int
    /// Maximum audio seconds to analyze per clip so long recordings stay fast.
    public var maxDurationSec: Double

    public init(minConfidence: Float = 0.25, maxTags: Int = 8, maxDurationSec: Double = 120) {
        self.minConfidence = minConfidence
        self.maxTags = maxTags
        self.maxDurationSec = maxDurationSec
    }

    public func analyze(_ file: MediaFile) async throws -> [SceneTag] {
        guard file.kind == .video else { return [] }
        return try await analyze(url: file.url)
    }

    public func analyze(url: URL) async throws -> [SceneTag] {
        guard let samples = try await decodeSamples(url: url) else { return [] }
        return try await analyze(samples: samples)
    }

    public static let sampleRate = 16_000.0

    /// Decodes the first `maxDurationSec` of the first audio track as 16 kHz mono Float32,
    /// or `nil` when there is no audio track. One read feeds both sound tags and speech.
    public func decodeSamples(url: URL) async throws -> [Float]? {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let audioTrack = audioTracks.first else { return nil }

        let reader = try AVAssetReader(asset: asset)
        if maxDurationSec > 0 && maxDurationSec.isFinite,
           let assetDuration = try? await asset.load(.duration),
           assetDuration.seconds.isFinite && assetDuration.seconds > maxDurationSec {
            reader.timeRange = CMTimeRange(
                start: .zero,
                duration: CMTime(seconds: maxDurationSec, preferredTimescale: 600)
            )
        }
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else {
            if let error = reader.error { throw error }
            return nil
        }

        var samples: [Float] = []
        samples.reserveCapacity(Int(Self.sampleRate * min(maxDurationSec > 0 ? maxDurationSec : 120, 600)))
        while reader.status == .reading {
            try Task.checkCancellation()
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
            guard numSamples > 0,
                  let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
                continue
            }
            let count = min(numSamples, CMBlockBufferGetDataLength(blockBuffer) / MemoryLayout<Float>.size)
            guard count > 0 else { continue }
            let start = samples.count
            samples.append(contentsOf: repeatElement(0, count: count))
            let status = samples.withUnsafeMutableBufferPointer { buf -> OSStatus in
                guard let base = buf.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(
                    blockBuffer,
                    atOffset: 0,
                    dataLength: count * MemoryLayout<Float>.size,
                    destination: base + start
                )
            }
            if status != kCMBlockBufferNoErr { samples.removeLast(count) }
        }

        if reader.status == .failed, let error = reader.error {
            throw error
        }
        return samples
    }

    /// Classifies ambient sounds in 16 kHz mono samples from `decodeSamples(url:)`.
    public func analyze(samples: [Float]) async throws -> [SceneTag] {
        guard !samples.isEmpty,
              let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                            sampleRate: Self.sampleRate,
                                            channels: 1,
                                            interleaved: false) else {
            return []
        }

        let streamAnalyzer = SNAudioStreamAnalyzer(format: pcmFormat)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: 1.5, preferredTimescale: 600)
        let observer = ClassificationCollector()
        try streamAnalyzer.add(request, withObserver: observer)

        let chunkSize = 4096
        guard let chunkBuffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(chunkSize)),
              let chunkChannel = chunkBuffer.floatChannelData?[0] else {
            return []
        }

        var offset = 0
        while offset < samples.count {
            try Task.checkCancellation()
            let count = min(chunkSize, samples.count - offset)
            samples.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                chunkChannel.update(from: base + offset, count: count)
            }
            chunkBuffer.frameLength = AVAudioFrameCount(count)
            streamAnalyzer.analyze(chunkBuffer, atAudioFramePosition: AVAudioFramePosition(offset))
            offset += count
        }

        streamAnalyzer.completeAnalysis()
        await observer.waitForCompletion()
        if let streamError = observer.error {
            throw streamError
        }
        return withExtendedLifetime((streamAnalyzer, request, observer)) {
            Self.aggregateClassifications(
                observer.windows,
                minConfidence: minConfidence,
                maxTags: maxTags
            )
        }
    }

    /// Aggregates time-window classification scores into top unique ambient sound tags.
    public static func aggregateClassifications(
        _ windows: [[(identifier: String, confidence: Double)]],
        minConfidence: Float,
        maxTags: Int
    ) -> [SceneTag] {
        guard maxTags > 0 else { return [] }
        var peakByLabel: [String: Float] = [:]
        for window in windows {
            for item in window {
                let label = item.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
                let conf = Float(item.confidence)
                guard !label.isEmpty, label != "silence", conf >= minConfidence else { continue }
                if let existing = peakByLabel[label], existing >= conf { continue }
                peakByLabel[label] = conf
            }
        }
        return peakByLabel
            .map { SceneTag(label: $0.key, confidence: $0.value) }
            .sorted { ($0.confidence, $1.label) > ($1.confidence, $0.label) }
            .prefix(maxTags)
            .map { $0 }
    }
}

private final class ClassificationCollector: NSObject, SNResultsObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var _windows: [[(identifier: String, confidence: Double)]] = []
    private var _error: Error?
    private var _completed = false
    private var _continuation: CheckedContinuation<Void, Never>?

    var windows: [[(identifier: String, confidence: Double)]] {
        lock.withLock { _windows }
    }

    var error: Error? {
        lock.withLock { _error }
    }

    func waitForCompletion() async {
        await withCheckedContinuation { continuation in
            let alreadyDone: Bool = lock.withLock {
                if _completed { return true }
                _continuation = continuation
                return false
            }
            if alreadyDone {
                continuation.resume()
            }
        }
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let classificationResult = result as? SNClassificationResult else { return }
        let items = classificationResult.classifications.map { ($0.identifier, $0.confidence) }
        lock.withLock {
            _windows.append(items)
        }
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        let cont: CheckedContinuation<Void, Never>? = lock.withLock {
            _error = error
            _completed = true
            let c = _continuation
            _continuation = nil
            return c
        }
        cont?.resume()
    }

    func requestDidComplete(_ request: SNRequest) {
        let cont: CheckedContinuation<Void, Never>? = lock.withLock {
            _completed = true
            let c = _continuation
            _continuation = nil
            return c
        }
        cont?.resume()
    }
}
