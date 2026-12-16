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
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let audioTrack = audioTracks.first else { return [] }

        let sampleRate = 16_000.0
        guard let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                            sampleRate: sampleRate,
                                            channels: 1,
                                            interleaved: false) else {
            return []
        }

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
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else {
            if let error = reader.error { throw error }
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

        var framePosition: AVAudioFramePosition = 0
        while reader.status == .reading {
            try Task.checkCancellation()
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
            guard numSamples > 0,
                  let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
                continue
            }
            let byteCount = CMBlockBufferGetDataLength(blockBuffer)
            let availableSamples = min(numSamples, byteCount / MemoryLayout<Float>.size)
            var offsetSamples = 0
            while offsetSamples < availableSamples {
                let count = min(chunkSize, availableSamples - offsetSamples)
                let copyStatus = CMBlockBufferCopyDataBytes(
                    blockBuffer,
                    atOffset: offsetSamples * MemoryLayout<Float>.size,
                    dataLength: count * MemoryLayout<Float>.size,
                    destination: chunkChannel
                )
                guard copyStatus == kCMBlockBufferNoErr else { break }
                chunkBuffer.frameLength = AVAudioFrameCount(count)
                streamAnalyzer.analyze(chunkBuffer, atAudioFramePosition: framePosition)
                framePosition += AVAudioFramePosition(count)
                offsetSamples += count
            }
        }

        if reader.status == .failed, let error = reader.error {
            throw error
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
