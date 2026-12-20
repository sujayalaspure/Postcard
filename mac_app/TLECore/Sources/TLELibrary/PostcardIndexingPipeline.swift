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
    /// Clips processed at once in the audio stage.
    public let audioConcurrency: Int

    private enum AudioOutcome: Sendable {
        case indexed(AudioAnalysisWrite)
        case failed
        case offline
    }
    private static let writeBatchSize = 16

    public init(
        store: LibraryStore,
        visualAnalyzer: MediaAnalyzer? = nil,
        soundAnalyzer: SoundTagAnalyzer = SoundTagAnalyzer(),
        speechTranscriber: (any SpeechTranscribing)? = nil,
        vlmGenerator: (any VLMStoryGenerating)? = nil,
        collageBuilder: MediaStoryCollage = MediaStoryCollage(),
        concurrency: Int = 2,
        audioConcurrency: Int = 3
    ) {
        self.store = store
        self.visualAnalyzer = visualAnalyzer
        self.soundAnalyzer = soundAnalyzer
        self.speechTranscriber = speechTranscriber
        self.vlmGenerator = vlmGenerator
        self.collageBuilder = collageBuilder
        self.concurrency = max(1, concurrency)
        self.audioConcurrency = max(1, audioConcurrency)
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
                    let soundAnalyzer = soundAnalyzer
                    let speechTranscriber = speechTranscriber
                    let store = store
                    // Several clips at once so one reads from disk while another is analyzed.
                    let width = max(1, audioConcurrency)
                    var pendingAudioWrites: [AudioAnalysisWrite] = []
                    pendingAudioWrites.reserveCapacity(Self.writeBatchSize)
                    do {
                        try await withThrowingTaskGroup(of: (AudioOutcome, String).self) { group in
                            var next = 0
                            var done = 0
                            func enqueue() {
                                guard next < candidates.count else { return }
                                let c = candidates[next]
                                next += 1
                                group.addTask {
                                    try Task.checkCancellation()
                                    guard FileManager.default.fileExists(atPath: c.file.path) else {
                                        return (.offline, c.file.path)
                                    }
                                    do {
                                        // Decode once; sound tags and speech share the samples.
                                        var soundTags: [String] = []
                                        var transcript: String?
                                        if let samples = try await soundAnalyzer.decodeSamples(url: c.file.url), !samples.isEmpty {
                                            soundTags = try await soundAnalyzer.analyze(samples: samples).map(\.label)
                                            if let speechTranscriber {
                                                transcript = try await speechTranscriber.transcribe(samples: samples)
                                            }
                                        }
                                        return (.indexed(AudioAnalysisWrite(mediaID: c.mediaID, soundTags: soundTags, transcript: transcript)), c.file.path)
                                    } catch is CancellationError {
                                        throw CancellationError()
                                    } catch {
                                        return (.failed, c.file.path)
                                    }
                                }
                            }
                            for _ in 0..<width { enqueue() }
                            while let (outcome, path) = try await group.next() {
                                switch outcome {
                                case .indexed(let write):
                                    pendingAudioWrites.append(write)
                                    summary.audioIndexed += 1
                                    if pendingAudioWrites.count >= Self.writeBatchSize {
                                        try store.saveAudioAnalysisBatch(pendingAudioWrites)
                                        pendingAudioWrites.removeAll(keepingCapacity: true)
                                    }
                                case .failed: summary.audioFailed += 1
                                case .offline: summary.offline += 1
                                }
                                done += 1
                                progress(PostcardIndexProgress(stage: .audio, done: done, total: total, currentPath: path))
                                enqueue()
                            }
                        }
                        if !pendingAudioWrites.isEmpty {
                            try store.saveAudioAnalysisBatch(pendingAudioWrites)
                            pendingAudioWrites.removeAll()
                        }
                    } catch {
                        if !pendingAudioWrites.isEmpty {
                            try? store.saveAudioAnalysisBatch(pendingAudioWrites)
                            pendingAudioWrites.removeAll()
                        }
                        throw error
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
                    var pendingVLMWrites: [VLMStoryWrite] = []
                    pendingVLMWrites.reserveCapacity(Self.writeBatchSize)
                    do {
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
                                pendingVLMWrites.append(VLMStoryWrite(
                                    mediaID: c.mediaID,
                                    vlmModel: vlmGenerator.modelID,
                                    story: result.story,
                                    actions: result.actions,
                                    objects: result.objects
                                ))
                                summary.vlmIndexed += 1
                                if pendingVLMWrites.count >= Self.writeBatchSize {
                                    try store.saveVLMStoryBatch(pendingVLMWrites)
                                    pendingVLMWrites.removeAll(keepingCapacity: true)
                                }
                            } catch is CancellationError {
                                throw CancellationError()
                            } catch {
                                summary.vlmFailed += 1
                            }
                            progress(PostcardIndexProgress(stage: .vlm, done: idx + 1, total: total, currentPath: c.file.path))
                        }
                        if !pendingVLMWrites.isEmpty {
                            try store.saveVLMStoryBatch(pendingVLMWrites)
                            pendingVLMWrites.removeAll()
                        }
                    } catch {
                        if !pendingVLMWrites.isEmpty {
                            try? store.saveVLMStoryBatch(pendingVLMWrites)
                            pendingVLMWrites.removeAll()
                        }
                        throw error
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

}
