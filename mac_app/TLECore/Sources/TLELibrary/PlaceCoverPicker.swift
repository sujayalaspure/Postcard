// Automatic place-cover selection: prefers scenic, representative photos using the visual
// index (MobileCLIP prompts + medoid + Vision scene tags) and falls back to a heuristic
// representative photo when a place is not visually indexed yet.

import Foundation
import TLEModels
import TLEStore
import TLEVision

public struct PlaceCoverPick: Sendable, Hashable {
    public var path: String
    /// True when chosen from visual index signals (CLIP embeddings / scene tags).
    public var isVisual: Bool

    public init(path: String, isVisual: Bool) {
        self.path = path
        self.isVisual = isVisual
    }
}

public enum PlaceCoverPicker {
    /// Positive / negative CLIP text vectors used to score cover candidates.
    public struct Prompts: Sendable, Hashable {
        public var positive: [Float]
        public var negative: [Float]

        public static let positiveText = "scenic travel photography, clear view of landscape, landmark, architecture, or people"
        public static let negativeText = "blurry dark photo, screenshot, document, receipt, text, inside pocket, pavement"

        public init(positive: [Float], negative: [Float]) {
            self.positive = positive
            self.negative = negative
        }

        public static func make(using model: ClipModel) throws -> Prompts {
            Prompts(
                positive: try model.embed(query: positiveText),
                negative: try model.embed(query: negativeText)
            )
        }
    }

    private static let junkTags: Set<String> = [
        "document", "screenshot", "text", "receipt", "computer_screen",
        "mobile_phone", "blackboard", "diagram", "chart", "menu", "qr_code",
    ]
    private static let scenicTags: Set<String> = [
        "outdoor", "landscape", "mountain", "architecture", "water", "beach",
        "sky", "temple", "monument", "cityscape", "nature", "forest", "river",
        "lake", "sunset", "sunrise", "ocean", "valley", "cliff", "building", "landmark",
    ]
    private static let nonRawPhotoExtensions: Set<String> = [
        "jpg", "jpeg", "heic", "heif", "png",
    ]

    /// Picks a cover for each requested `placeID` that has at least one reachable file.
    /// Processes places in chunks so memory stays small even for large libraries.
    public static func pickCovers(
        for placeIDs: [Int64],
        store: LibraryStore,
        modelID: String?,
        prompts: Prompts?,
        isAvailable: @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) throws -> [Int64: PlaceCoverPick] {
        guard !placeIDs.isEmpty else { return [:] }
        var picks: [Int64: PlaceCoverPick] = [:]
        for start in stride(from: 0, to: placeIDs.count, by: 64) {
            if Task.isCancelled { break }
            let slice = Array(placeIDs[start..<min(start + 64, placeIDs.count)])
            let grouped = try store.coverCandidates(forPlaceIDs: slice, model: modelID)
            for id in slice {
                if Task.isCancelled { break }
                if let candidates = grouped[id],
                   let pick = pickCover(from: candidates, prompts: prompts, isAvailable: isAvailable) {
                    picks[id] = pick
                }
            }
        }
        return picks
    }

    /// Picks the best cover from a single place's capture-ordered candidates.
    public static func pickCover(
        from candidates: [CoverCandidate],
        prompts: Prompts? = nil,
        isAvailable: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> PlaceCoverPick? {
        let availablePhotos = candidates.filter { $0.kind == .photo && isAvailable($0.path) }
        let pool: [CoverCandidate]
        if !availablePhotos.isEmpty {
            pool = availablePhotos
        } else {
            pool = candidates.filter { $0.kind == .video && isAvailable($0.path) }
        }
        guard !pool.isEmpty else { return nil }

        // Prefer visual-index scoring when at least one candidate has an embedding or scene tags.
        let visualIndices = pool.indices.filter {
            pool[$0].embeddingData != nil || !pool[$0].tags.isEmpty
        }
        if !visualIndices.isEmpty {
            return pickVisual(pool: pool, visualIndices: visualIndices, prompts: prompts)
        }
        return pickHeuristic(pool: pool)
    }

    private static func pickVisual(
        pool: [CoverCandidate],
        visualIndices: [Int],
        prompts: Prompts?
    ) -> PlaceCoverPick {
        var decoded: [Int: [Float]] = [:]
        decoded.reserveCapacity(visualIndices.count)
        for idx in visualIndices {
            if let data = pool[idx].embeddingData, !data.isEmpty {
                decoded[idx] = EmbeddingCodec.decode(data)
            }
        }

        // Up to 32 evenly spaced embeddings to estimate how representative each candidate is.
        let embeddedIndices = visualIndices.filter { decoded[$0] != nil }
        let sampleEmbeddings: [[Float]]
        if embeddedIndices.count >= 2 {
            let strideStep = max(1, embeddedIndices.count / 32)
            sampleEmbeddings = stride(from: 0, to: embeddedIndices.count, by: strideStep)
                .prefix(32)
                .compactMap { decoded[embeddedIndices[$0]] }
        } else {
            sampleEmbeddings = []
        }

        let mid = pool.count / 2
        var bestIndex = visualIndices[0]
        var bestScore = -Float.greatestFiniteMagnitude
        var bestMidDist = Int.max

        for idx in visualIndices {
            let cand = pool[idx]
            var score: Float = 0

            if let emb = decoded[idx] {
                if let prompts, emb.count == prompts.positive.count, emb.count == prompts.negative.count {
                    score += EmbeddingCodec.dot(emb, prompts.positive) - EmbeddingCodec.dot(emb, prompts.negative)
                }
                if !sampleEmbeddings.isEmpty {
                    var sum: Float = 0
                    for s in sampleEmbeddings where s.count == emb.count {
                        sum += EmbeddingCodec.dot(emb, s)
                    }
                    score += 0.35 * (sum / Float(sampleEmbeddings.count))
                }
            }

            var maxJunk: Float = 0
            var maxScenic: Float = 0
            for tag in cand.tags {
                let lower = tag.label.lowercased()
                if junkTags.contains(lower) { maxJunk = max(maxJunk, tag.confidence) }
                if scenicTags.contains(lower) { maxScenic = max(maxScenic, tag.confidence) }
            }
            score -= 0.25 * maxJunk
            score += 0.08 * maxScenic

            if (1...4).contains(cand.people) {
                score += 0.03
            }
            if cand.gpsSource == .metadata {
                score += 0.02
            }

            let midDist = abs(idx - mid)
            if score > bestScore + 1e-5 || (abs(score - bestScore) <= 1e-5 && midDist < bestMidDist) {
                bestScore = score
                bestIndex = idx
                bestMidDist = midDist
            }
        }
        return PlaceCoverPick(path: pool[bestIndex].path, isVisual: true)
    }

    private static func pickHeuristic(pool: [CoverCandidate]) -> PlaceCoverPick {
        let gpsPool = pool.filter { $0.gpsSource == .metadata }
        let step1 = gpsPool.isEmpty ? pool : gpsPool
        let standardPool = step1.filter {
            let ext = ($0.path as NSString).pathExtension.lowercased()
            return nonRawPhotoExtensions.contains(ext)
        }
        let finalPool = standardPool.isEmpty ? step1 : standardPool
        return PlaceCoverPick(path: finalPool[finalPool.count / 2].path, isVisual: false)
    }
}
