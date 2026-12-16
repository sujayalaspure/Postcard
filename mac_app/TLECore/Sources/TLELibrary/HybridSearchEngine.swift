// Hybrid search combining SQLite FTS5 BM25 text matches with optional MobileCLIP frame similarity.

import Foundation
import TLEModels
import TLEStore
import TLEVision

public final class HybridSearchEngine: Sendable {
    public let store: LibraryStore
    public let frameSearch: FrameSearch?
    private let queryEmbedder: (@Sendable (String) throws -> [Float])?

    /// Creates a hybrid search engine using `model` and its stored embeddings when provided,
    /// or FTS5-only search when `model` is nil.
    public init(store: LibraryStore, model: ClipModel? = nil) throws {
        self.store = store
        if let model {
            let embeddings = try store.frameEmbeddings(model: model.files.modelID, dimension: model.dimension)
            self.frameSearch = FrameSearch(embeddings: embeddings)
            self.queryEmbedder = { try model.embed(query: $0) }
        } else {
            self.frameSearch = nil
            self.queryEmbedder = nil
        }
    }

    /// Creates a hybrid search engine with an explicit `FrameSearch` and query embedder.
    public init(
        store: LibraryStore,
        frameSearch: FrameSearch?,
        queryEmbedder: (@Sendable (String) throws -> [Float])? = nil
    ) {
        self.store = store
        self.frameSearch = frameSearch
        self.queryEmbedder = queryEmbedder
    }

    public func search(
        _ query: String,
        filter: MediaGridFilter = MediaGridFilter(),
        limit: Int = 100,
        minVisualScore: Float = 0.12,
        textWeight: Double = 0.55,
        visualWeight: Double = 0.45,
        autoPerson: Bool = true
    ) throws -> [HybridSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        let ftsHits = try store.searchMediaFTS(query: trimmed, filter: filter, limit: max(limit * 4, 400))

        var visualHits: [FrameHit] = []
        if let frameSearch, let queryEmbedder, frameSearch.embeddings.count > 0 {
            let queryVector = try queryEmbedder(trimmed)
            let allowedIDs = try store.filteredMediaIDs(filter: filter)
            let frameFilter = FrameSearchFilter(
                requirePerson: autoPerson && QueryHints.mentionsPerson(trimmed),
                mediaIDs: allowedIDs
            )
            visualHits = frameSearch.search(
                queryVector,
                limit: max(limit * 2, 200),
                minScore: minVisualScore,
                filter: frameFilter
            )
        }

        return Self.blendHits(
            ftsHits: ftsHits,
            visualHits: visualHits,
            limit: limit,
            textWeight: textWeight,
            visualWeight: visualWeight
        )
    }

    static func blendHits(
        ftsHits: [(mediaID: Int64, score: Double)],
        visualHits: [FrameHit],
        limit: Int,
        textWeight: Double,
        visualWeight: Double
    ) -> [HybridSearchHit] {
        guard limit > 0 else { return [] }
        if ftsHits.isEmpty && visualHits.isEmpty { return [] }

        let maxFTS = ftsHits.map(\.score).max() ?? 0
        var ftsNormByID: [Int64: Double] = [:]
        ftsNormByID.reserveCapacity(ftsHits.count)
        for hit in ftsHits {
            let norm = maxFTS > 0 ? (hit.score / maxFTS) : 1.0
            if let prev = ftsNormByID[hit.mediaID], prev >= norm { continue }
            ftsNormByID[hit.mediaID] = norm
        }

        let maxVisual = visualHits.map { Double($0.score) }.max() ?? 0
        var visualByID: [Int64: (norm: Double, moments: [Double])] = [:]
        visualByID.reserveCapacity(visualHits.count)
        for hit in visualHits {
            let norm = maxVisual > 0 ? max(0, Double(hit.score) / maxVisual) : 0
            visualByID[hit.mediaID] = (norm, hit.moments)
        }

        let hasBothSignals = !ftsNormByID.isEmpty && !visualByID.isEmpty
        let totalWeight = textWeight + visualWeight
        let tWeight = totalWeight > 0 ? textWeight / totalWeight : 0.5
        let vWeight = totalWeight > 0 ? visualWeight / totalWeight : 0.5

        let allIDs = Set(ftsNormByID.keys).union(visualByID.keys)
        var results: [HybridSearchHit] = []
        results.reserveCapacity(allIDs.count)

        for mediaID in allIDs {
            let textScore = ftsNormByID[mediaID]
            let visual = visualByID[mediaID]
            let reason: HybridSearchMatchReason
            let finalScore: Double

            switch (textScore, visual) {
            case let (t?, v?):
                reason = .hybrid
                finalScore = tWeight * t + vWeight * v.norm
            case let (t?, nil):
                reason = .text
                finalScore = hasBothSignals ? (tWeight * t) : t
            case let (nil, v?):
                reason = .visual
                finalScore = hasBothSignals ? (vWeight * v.norm) : v.norm
            case (nil, nil):
                continue
            }

            results.append(HybridSearchHit(
                mediaID: mediaID,
                score: finalScore,
                matchedMoments: visual?.moments ?? [],
                matchReason: reason
            ))
        }

        results.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.matchedMoments.count != $1.matchedMoments.count {
                return $0.matchedMoments.count > $1.matchedMoments.count
            }
            return $0.mediaID > $1.mediaID
        }
        return Array(results.prefix(limit))
    }
}
