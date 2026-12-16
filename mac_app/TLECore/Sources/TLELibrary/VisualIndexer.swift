// Builds the visual index for natural-language search, separately from (and after) the GPS scan.
//
// Incremental: only media that are new, changed on disk, or indexed by another model/indexer
// version are processed. Files on unplugged drives are skipped without a record, so they are
// picked up when the drive is back. Cancelling keeps everything indexed so far.

import Foundation
import TLEModels
import TLEStore
import TLEVision

public struct VisualIndexProgress: Sendable, Hashable {
    public var total: Int
    public var done: Int
    public var frames: Int
    public var failed: Int
    public var offline: Int
    public var currentPath: String?
    public var filesPerSecond: Double
}

public struct VisualIndexSummary: Sendable, Hashable {
    public var candidates: Int
    public var indexed: Int
    public var failed: Int
    public var offline: Int
    public var frames: Int
    public var photoSeconds: Double
    public var videoSeconds: Double
    public var photos: Int
    public var videos: Int
    public var duration: Double
    /// Path → error for files that could not be analysed (first few).
    public var errors: [String: String]
}

public final class VisualIndexer: Sendable {
    public let store: LibraryStore
    public let analyzer: MediaAnalyzer
    /// Files analysed at once. Decoding dominates; 2–4 suits a USB drive, more for an internal SSD.
    public let concurrency: Int

    public init(store: LibraryStore, analyzer: MediaAnalyzer, concurrency: Int = 4) {
        self.store = store; self.analyzer = analyzer; self.concurrency = max(1, concurrency)
    }

    public var modelID: String { analyzer.model.files.modelID }

    public func pending(folders: [String]? = nil) throws -> [VisualIndexCandidate] {
        try store.visualIndexCandidates(model: modelID, underFolders: folders)
    }

    /// Indexes pending media. `limit` caps how many files are processed (useful for trying it out).
    public func run(folders: [String]? = nil, limit: Int? = nil,
                    progress: @escaping @Sendable (VisualIndexProgress) -> Void = { _ in }) async throws -> VisualIndexSummary {
        let started = Date()
        var candidates = try pending(folders: folders)
        if let limit { candidates = Array(candidates.prefix(limit)) }

        var summary = VisualIndexSummary(candidates: candidates.count, indexed: 0, failed: 0, offline: 0, frames: 0,
                                         photoSeconds: 0, videoSeconds: 0, photos: 0, videos: 0, duration: 0, errors: [:])
        var lastEmit = Date.distantPast
        func emit(_ path: String?, force: Bool = false) {
            let now = Date()
            guard force || now.timeIntervalSince(lastEmit) > 0.25 else { return }
            lastEmit = now
            let done = summary.indexed + summary.failed + summary.offline
            let elapsed = now.timeIntervalSince(started)
            progress(VisualIndexProgress(total: candidates.count, done: done, frames: summary.frames,
                                         failed: summary.failed, offline: summary.offline, currentPath: path,
                                         filesPerSecond: elapsed > 0 ? Double(done) / elapsed : 0))
        }

        enum Outcome: Sendable {
            case indexed(frames: [IndexedFrame], ocrText: String?, seconds: Double)
            case failed(String)
            case offline
        }
        let store = self.store, analyzer = self.analyzer, model = self.modelID
        var pendingSaves: [(candidate: VisualIndexCandidate, frames: [IndexedFrame], error: String?)] = []
        var pendingOCRs: [(mediaID: Int64, ocrText: String?)] = []
        pendingSaves.reserveCapacity(32)
        var lastFlush = Date()

        func flushSaves() throws {
            guard !pendingSaves.isEmpty else { return }
            try store.saveVisualIndexBatch(pendingSaves, model: model)
            for (mediaID, ocrText) in pendingOCRs {
                if let ocrText {
                    try store.setOCRText(mediaID: mediaID, text: ocrText)
                } else {
                    try store.rebuildMediaFTS(mediaID: mediaID)
                }
            }
            pendingSaves.removeAll(keepingCapacity: true)
            pendingOCRs.removeAll(keepingCapacity: true)
            lastFlush = Date()
        }

        do {
            try await withThrowingTaskGroup(of: (VisualIndexCandidate, Outcome).self) { group in
                var next = 0
                func launch() {
                    guard next < candidates.count else { return }
                    let c = candidates[next]
                    next += 1
                    group.addTask {
                        guard FileManager.default.fileExists(atPath: c.file.path) else { return (c, .offline) }
                        let t0 = Date()
                        do {
                            let result = try await analyzer.analyseDetailed(c.file)
                            return (c, .indexed(frames: result.frames, ocrText: result.ocrText,
                                                seconds: Date().timeIntervalSince(t0)))
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            return (c, .failed(String(describing: error)))
                        }
                    }
                }
                for _ in 0..<concurrency { launch() }
                while let (c, outcome) = try await group.next() {
                    switch outcome {
                    case .indexed(let frames, let ocrText, let seconds):
                        summary.indexed += 1
                        summary.frames += frames.count
                        if c.file.kind == .video { summary.videos += 1; summary.videoSeconds += seconds }
                        else { summary.photos += 1; summary.photoSeconds += seconds }
                        pendingSaves.append((c, frames, nil))
                        pendingOCRs.append((c.mediaID, ocrText))
                    case .failed(let message):
                        summary.failed += 1
                        if summary.errors.count < 20 { summary.errors[c.file.path] = message }
                        pendingSaves.append((c, [], message))
                    case .offline:
                        summary.offline += 1
                    }
                    if pendingSaves.count >= 25 || Date().timeIntervalSince(lastFlush) >= 1.5 {
                        try flushSaves()
                    }
                    emit(c.file.path)
                    try Task.checkCancellation()
                    launch()
                }
            }
            try flushSaves()
        } catch {
            try? flushSaves()
            throw error
        }
        emit(nil, force: true)
        summary.duration = Date().timeIntervalSince(started)
        return summary
    }
}

/// Natural-language search over the visual index.
public final class VisualSearchService: Sendable {
    public struct Result: Sendable, Hashable {
        public var media: MediaInfo
        public var hit: FrameHit
        public var tags: [SceneTag]
    }

    public let store: LibraryStore
    public let model: ClipModel
    public let index: FrameSearch

    /// Loads every stored embedding for the model into memory.
    public init(store: LibraryStore, model: ClipModel) throws {
        self.store = store
        self.model = model
        self.index = FrameSearch(embeddings: try store.frameEmbeddings(model: model.files.modelID, dimension: model.dimension))
    }

    public var frameCount: Int { index.embeddings.count }

    /// With `autoPerson`, a query that mentions a person ("me standing on a road") only matches
    /// frames where Vision detected someone (see `QueryHints`).
    public func search(_ query: String, limit: Int = 20, minScore: Float = 0,
                       filter: FrameSearchFilter = FrameSearchFilter(), autoPerson: Bool = true) throws -> [Result] {
        var filter = filter
        if autoPerson && QueryHints.mentionsPerson(query) { filter.requirePerson = true }
        let q = try model.embed(query: query)
        // Ask for extra hits: Live Photo pairs (IMG_1234.HEIC + IMG_1234.MOV) collapse into one.
        let hits = index.search(q, limit: limit * 2, minScore: minScore, filter: filter)
        let info = try store.mediaInfo(ids: hits.map(\.mediaID))
        var seen = Set<String>()
        var kept: [(media: MediaInfo, hit: FrameHit)] = []
        kept.reserveCapacity(min(limit, hits.count))
        for hit in hits {
            guard let media = info[hit.mediaID] else { continue }
            guard seen.insert(Self.livePhotoKey(media.path)).inserted else { continue }
            kept.append((media, hit))
            if kept.count == limit { break }
        }
        let tagsByFrame = try store.frameTags(frameIDs: kept.map(\.hit.frameID))
        return kept.map { Result(media: $0.media, hit: $0.hit, tags: tagsByFrame[$0.hit.frameID] ?? []) }
    }

    /// Same folder and file name without extension: a Live Photo's still and its video.
    static func livePhotoKey(_ path: String) -> String {
        (path as NSString).deletingPathExtension.lowercased()
    }
}
