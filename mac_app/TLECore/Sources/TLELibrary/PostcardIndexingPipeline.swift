// Resumable multi-stage Postcard V2 indexing pipeline:
//   Stage A: Vision + OCR + MobileCLIP embeddings
//   Stage B: Audio sound classification + WhisperKit speech transcription
//   Stage C: VLM storyboard collage story & action/object tags (unloading weights on exit)

import AVFoundation
import CoreMedia
import Foundation
import TLEModels
import TLEStore
import TLEVision

public enum PostcardIndexStage: String, Codable, Sendable, CaseIterable {
    case vision
    case audio
    case vlm
}

public struct PostcardIndexProgress: Sendable, Hashable {
    public var stage: PostcardIndexStage
    public var done: Int
    public var total: Int
    public var currentPath: String?

    public init(stage: PostcardIndexStage, done: Int, total: Int, currentPath: String? = nil) {
        self.stage = stage
        self.done = done
        self.total = total
        self.currentPath = currentPath
    }
}

public struct PostcardIndexSummary: Sendable, Hashable {
    public var visionIndexed: Int = 0
    public var audioIndexed: Int = 0
    public var audioFailed: Int = 0
    public var vlmIndexed: Int = 0
    public var vlmFailed: Int = 0
    public var offline: Int = 0

    public init() {}
}

public final class PostcardIndexingPipeline: Sendable {
    public let store: LibraryStore
    public let visualAnalyzer: MediaAnalyzer?
    public let soundAnalyzer: SoundTagAnalyzer
    public let speechTranscriber: (any SpeechTranscribing)?
    public let vlmGenerator: (any VLMStoryGenerating)?
    public let collageBuilder: MediaStoryCollage
    public let concurrency: Int

    public init(
        store: LibraryStore,
        visualAnalyzer: MediaAnalyzer? = nil,
        soundAnalyzer: SoundTagAnalyzer = SoundTagAnalyzer(),
        speechTranscriber: (any SpeechTranscribing)? = nil,
        vlmGenerator: (any VLMStoryGenerating)? = nil,
        collageBuilder: MediaStoryCollage = MediaStoryCollage(),
        concurrency: Int = 2
    ) {
        self.store = store
        self.visualAnalyzer = visualAnalyzer
        self.soundAnalyzer = soundAnalyzer
        self.speechTranscriber = speechTranscriber
        self.vlmGenerator = vlmGenerator
        self.collageBuilder = collageBuilder
        self.concurrency = max(1, concurrency)
    }

    public func run(
        folders: [String]? = nil,
        stages: Set<PostcardIndexStage> = Set(PostcardIndexStage.allCases),
        limit: Int? = nil,
        progress: @escaping @Sendable (PostcardIndexProgress) -> Void = { _ in }
    ) async throws -> PostcardIndexSummary {
        var summary = PostcardIndexSummary()

        // Stage A: Vision + OCR + Embeddings
        if stages.contains(.vision), let visualAnalyzer {
            try Task.checkCancellation()
            let indexer = VisualIndexer(store: store, analyzer: visualAnalyzer, concurrency: concurrency)
            let visSummary = try await indexer.run(folders: folders, limit: limit) { p in
                progress(PostcardIndexProgress(
                    stage: .vision,
                    done: p.done,
                    total: p.total,
                    currentPath: p.currentPath
                ))
            }
            summary.visionIndexed += visSummary.indexed
            summary.offline += visSummary.offline
        }

        // Stage B: Audio (SoundAnalysis + SpeechTranscribing)
        if stages.contains(.audio) {
            try Task.checkCancellation()
            var candidates = try store.fetchAudioIndexCandidates(underFolders: folders)
            if let limit { candidates = Array(candidates.prefix(max(0, limit))) }
            if !candidates.isEmpty {
                if let speechTranscriber {
                    try await speechTranscriber.load()
                }
                do {
                    let total = candidates.count
                    for (idx, c) in candidates.enumerated() {
                        try Task.checkCancellation()
                        guard FileManager.default.fileExists(atPath: c.file.path) else {
                            summary.offline += 1
                            progress(PostcardIndexProgress(stage: .audio, done: idx + 1, total: total, currentPath: c.file.path))
                            continue
                        }
                        do {
                            let soundTags = try await soundAnalyzer.analyze(c.file).map(\.label)
                            var transcript: String?
                            if let speechTranscriber {
                                if let wavURL = try await Self.extractAudioToTempWAV(url: c.file.url, maxDurationSec: soundAnalyzer.maxDurationSec) {
                                    defer { try? FileManager.default.removeItem(at: wavURL) }
                                    transcript = try await speechTranscriber.transcribe(audioURL: wavURL)
                                }
                            }
                            try store.saveAudioAnalysis(mediaID: c.mediaID, soundTags: soundTags, transcript: transcript)
                            summary.audioIndexed += 1
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            summary.audioFailed += 1
                        }
                        progress(PostcardIndexProgress(stage: .audio, done: idx + 1, total: total, currentPath: c.file.path))
                    }
                    if let speechTranscriber {
                        await speechTranscriber.unload()
                    }
                } catch {
                    if let speechTranscriber {
                        await speechTranscriber.unload()
                    }
                    throw error
                }
            }
        }

        // Stage C: VLM Story
        if stages.contains(.vlm), let vlmGenerator {
            try Task.checkCancellation()
            var candidates = try store.fetchVLMStoryCandidates(vlmModel: vlmGenerator.modelID, underFolders: folders)
            if let limit { candidates = Array(candidates.prefix(max(0, limit))) }
            if !candidates.isEmpty {
                try await vlmGenerator.load()
                do {
                    let total = candidates.count
                    for (idx, c) in candidates.enumerated() {
                        try Task.checkCancellation()
                        guard FileManager.default.fileExists(atPath: c.file.path) else {
                            summary.offline += 1
                            progress(PostcardIndexProgress(stage: .vlm, done: idx + 1, total: total, currentPath: c.file.path))
                            continue
                        }
                        do {
                            let collage = try await collageBuilder.buildCollage(
                                for: c.file,
                                preferredTimestamps: c.frameTimestamps
                            )
                            let fileName = (c.file.path as NSString).lastPathComponent
                            let result = try await vlmGenerator.describe(
                                collage: collage,
                                kind: c.file.kind,
                                fileName: fileName
                            )
                            try store.saveVLMStory(
                                mediaID: c.mediaID,
                                vlmModel: vlmGenerator.modelID,
                                story: result.story,
                                actions: result.actions,
                                objects: result.objects
                            )
                            summary.vlmIndexed += 1
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            summary.vlmFailed += 1
                        }
                        progress(PostcardIndexProgress(stage: .vlm, done: idx + 1, total: total, currentPath: c.file.path))
                    }
                    await vlmGenerator.unload()
                } catch {
                    await vlmGenerator.unload()
                    throw error
                }
            }
        }

        return summary
    }

    /// Exports the first audio track of `url` into a temporary 16 kHz mono WAV file for speech
    /// transcription, returning `nil` when the asset has no audio track.
    static func extractAudioToTempWAV(url: URL, maxDurationSec: Double) async throws -> URL? {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = audioTracks.first else { return nil }

        let sampleRate = 16_000.0
        let reader = try AVAssetReader(asset: asset)
        if maxDurationSec > 0 && maxDurationSec.isFinite,
           let duration = try? await asset.load(.duration),
           duration.seconds.isFinite && duration.seconds > maxDurationSec {
            reader.timeRange = CMTimeRange(
                start: .zero,
                duration: CMTime(seconds: maxDurationSec, preferredTimescale: 600)
            )
        }
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else {
            if let error = reader.error { throw error }
            return nil
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tle-speech-\(UUID().uuidString).wav")
        let wavSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        guard let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                            sampleRate: sampleRate,
                                            channels: 1,
                                            interleaved: false) else {
            return nil
        }

        do {
            let wavFile = try AVAudioFile(
                forWriting: tempURL,
                settings: wavSettings,
                commonFormat: .pcmFormatInt16,
                interleaved: false
            )
            while reader.status == .reading {
                try Task.checkCancellation()
                guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
                let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
                guard numSamples > 0,
                      let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
                    continue
                }
                let byteCount = CMBlockBufferGetDataLength(blockBuffer)
                let count = min(numSamples, byteCount / MemoryLayout<Int16>.size)
                guard count > 0,
                      let pcmBuffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(count)),
                      let dst = pcmBuffer.int16ChannelData?[0] else {
                    continue
                }
                let status = CMBlockBufferCopyDataBytes(
                    blockBuffer,
                    atOffset: 0,
                    dataLength: count * MemoryLayout<Int16>.size,
                    destination: dst
                )
                if status == kCMBlockBufferNoErr {
                    pcmBuffer.frameLength = AVAudioFrameCount(count)
                    try wavFile.write(from: pcmBuffer)
                }
            }
            if reader.status == .failed, let error = reader.error {
                throw error
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
        return tempURL
    }
}
