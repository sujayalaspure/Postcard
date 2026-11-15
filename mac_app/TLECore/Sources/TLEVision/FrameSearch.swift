// Brute-force similarity search over every stored frame.
//
// 200k frames × 512 dims is ~100M multiply-adds per query: a few tens of milliseconds with
// Accelerate, so no approximate index is needed. Frames stay packed as float16 and are unpacked
// in blocks, keeping memory at half of a float32 matrix.

import Accelerate
import Foundation
import TLEModels

public struct FrameHit: Sendable, Hashable {
    public var mediaID: Int64
    /// The best frame (its tags are in `frame_tags`).
    public var frameID: Int64
    public var score: Float
    /// Best-matching moment in a video; nil for photos.
    public var timeSec: Double?
    /// Other matching moments in the same video (score within `momentMargin` of the best), sorted by time.
    public var moments: [Double]
    public var people: Int
}

public struct FrameSearchFilter: Sendable {
    /// Only frames with at least one detected person.
    public var requirePerson = false
    /// Restrict to these media ids (e.g. a date/place/kind filter resolved from SQL). nil = all.
    public var mediaIDs: Set<Int64>?

    public init(requirePerson: Bool = false, mediaIDs: Set<Int64>? = nil) {
        self.requirePerson = requirePerson; self.mediaIDs = mediaIDs
    }
}

public struct FrameSearch: Sendable {
    public let embeddings: FrameEmbeddings
    private static let block = 4096

    public init(embeddings: FrameEmbeddings) {
        self.embeddings = embeddings
    }

    /// Similarity (dot product of unit vectors) of the query with every frame.
    public func scores(for query: [Float]) -> [Float] {
        let n = embeddings.count, d = embeddings.dimension
        precondition(query.count == d, "query dimension \(query.count) != \(d)")
        var scores = [Float](repeating: 0, count: n)
        var rows = [Float](repeating: 0, count: Self.block * d)
        var start = 0
        while start < n {
            let count = min(Self.block, n - start)
            EmbeddingCodec.decode(embeddings.packed, into: &rows, offset: start * d, count: count * d)
            rows.withUnsafeBufferPointer { m in
                scores.withUnsafeMutableBufferPointer { out in
                    // out[start..<start+count] = M (count×d) · query (d×1)
                    vDSP_mmul(m.baseAddress!, 1, query, 1, out.baseAddress! + start, 1,
                              vDSP_Length(count), 1, vDSP_Length(d))
                }
            }
            start += count
        }
        return scores
    }

    /// Best media for the query: each file appears once, at its best frame.
    public func search(_ query: [Float], limit: Int = 20, minScore: Float = 0,
                       filter: FrameSearchFilter = FrameSearchFilter(), momentMargin: Float = 0.02) -> [FrameHit] {
        let scores = scores(for: query)
        var best: [Int64: Int] = [:]           // media id → frame index of its best frame
        for i in 0..<scores.count where scores[i] >= minScore {
            if filter.requirePerson && embeddings.people[i] == 0 { continue }
            let media = embeddings.mediaIDs[i]
            if let allowed = filter.mediaIDs, !allowed.contains(media) { continue }
            if let j = best[media], scores[j] >= scores[i] { continue }
            best[media] = i
        }
        let top = best.values.sorted { scores[$0] > scores[$1] }.prefix(limit)
        let topMedia = Set(top.map { embeddings.mediaIDs[$0] })

        // Collect the other strong moments of each top video.
        var moments: [Int64: [Double]] = [:]
        for i in 0..<scores.count {
            let media = embeddings.mediaIDs[i]
            guard topMedia.contains(media), let t = embeddings.times[i], let b = best[media],
                  scores[i] >= scores[b] - momentMargin else { continue }
            if filter.requirePerson && embeddings.people[i] == 0 { continue }
            moments[media, default: []].append(t)
        }
        return top.map { i in
            let media = embeddings.mediaIDs[i]
            return FrameHit(mediaID: media, frameID: embeddings.frameIDs[i], score: scores[i], timeSec: embeddings.times[i],
                            moments: (moments[media] ?? []).sorted(), people: embeddings.people[i])
        }
    }
}
