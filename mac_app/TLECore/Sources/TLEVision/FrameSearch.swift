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
        guard n > 0, d > 0, query.count == d else { return [] }
        let chunkSize = 1024
        var scores = [Float](repeating: 0, count: n)
        let chunkCount = (n + chunkSize - 1) / chunkSize
        if chunkCount == 1 {
            var rows = [Float](repeating: 0, count: n * d)
            EmbeddingCodec.decode(embeddings.packed, into: &rows, offset: 0, count: n * d)
            rows.withUnsafeBufferPointer { m in
                query.withUnsafeBufferPointer { q in
                    scores.withUnsafeMutableBufferPointer { out in
                        guard let mPtr = m.baseAddress, let qPtr = q.baseAddress, let outPtr = out.baseAddress else { return }
                        vDSP_mmul(mPtr, 1, qPtr, 1, outPtr, 1,
                                  vDSP_Length(n), 1, vDSP_Length(d))
                    }
                }
            }
            return scores
        }

        final class SendableOut: @unchecked Sendable {
            let ptr: UnsafeMutablePointer<Float>
            init(_ ptr: UnsafeMutablePointer<Float>) { self.ptr = ptr }
        }
        final class SendableIn: @unchecked Sendable {
            let ptr: UnsafePointer<Float>
            init(_ ptr: UnsafePointer<Float>) { self.ptr = ptr }
        }
        let packed = embeddings.packed
        let workerCount = max(1, min(chunkCount, ProcessInfo.processInfo.activeProcessorCount))
        let chunksPerWorker = (chunkCount + workerCount - 1) / workerCount
        query.withUnsafeBufferPointer { q in
            scores.withUnsafeMutableBufferPointer { out in
                guard let qPtr = q.baseAddress, let outPtr = out.baseAddress else { return }
                let qBox = SendableIn(qPtr)
                let outBox = SendableOut(outPtr)
                DispatchQueue.concurrentPerform(iterations: workerCount) { workerIdx in
                    let firstChunk = workerIdx * chunksPerWorker
                    let endChunk = min(chunkCount, firstChunk + chunksPerWorker)
                    guard firstChunk < endChunk else { return }
                    var rows = [Float](repeating: 0, count: chunkSize * d)
                    for chunkIdx in firstChunk..<endChunk {
                        let start = chunkIdx * chunkSize
                        let count = min(chunkSize, n - start)
                        EmbeddingCodec.decode(packed, into: &rows, offset: start * d, count: count * d)
                        rows.withUnsafeBufferPointer { m in
                            guard let mPtr = m.baseAddress else { return }
                            vDSP_mmul(mPtr, 1, qBox.ptr, 1, outBox.ptr + start, 1,
                                      vDSP_Length(count), 1, vDSP_Length(d))
                        }
                    }
                }
            }
        }
        return scores
    }

    /// Best media for the query: each file appears once, at its best frame.
    public func search(_ query: [Float], limit: Int = 20, minScore: Float = 0,
                       filter: FrameSearchFilter = FrameSearchFilter(), momentMargin: Float = 0.02) -> [FrameHit] {
        let n = embeddings.count, d = embeddings.dimension
        guard n > 0, d > 0, query.count == d else { return [] }

        // When filters narrow the candidate set, decode and multiply only matching frames.
        if filter.requirePerson || filter.mediaIDs != nil {
            var candIndices: [Int] = []
            candIndices.reserveCapacity(min(n, 1024))
            for i in 0..<n {
                if filter.requirePerson && embeddings.people[i] == 0 { continue }
                if let allowed = filter.mediaIDs, !allowed.contains(embeddings.mediaIDs[i]) { continue }
                candIndices.append(i)
            }
            guard !candIndices.isEmpty else { return [] }
            if candIndices.count * 2 < n {
                let candCount = candIndices.count
                var candScores = [Float](repeating: 0, count: candCount)
                let chunkSize = 256
                let chunkCount = (candCount + chunkSize - 1) / chunkSize
                let workerCount = max(1, min(chunkCount, ProcessInfo.processInfo.activeProcessorCount))
                let chunksPerWorker = (chunkCount + workerCount - 1) / workerCount
                final class SendableOut: @unchecked Sendable {
                    let ptr: UnsafeMutablePointer<Float>
                    init(_ ptr: UnsafeMutablePointer<Float>) { self.ptr = ptr }
                }
                final class SendableIn: @unchecked Sendable {
                    let ptr: UnsafePointer<Float>
                    init(_ ptr: UnsafePointer<Float>) { self.ptr = ptr }
                }
                let packed = embeddings.packed
                let indices = candIndices
                query.withUnsafeBufferPointer { q in
                    candScores.withUnsafeMutableBufferPointer { out in
                        guard let qPtr = q.baseAddress, let outPtr = out.baseAddress else { return }
                        let qBox = SendableIn(qPtr)
                        let outBox = SendableOut(outPtr)
                        DispatchQueue.concurrentPerform(iterations: workerCount) { workerIdx in
                            let firstChunk = workerIdx * chunksPerWorker
                            let endChunk = min(chunkCount, firstChunk + chunksPerWorker)
                            guard firstChunk < endChunk else { return }
                            var rows = [Float](repeating: 0, count: chunkSize * d)
                            var singleRow = [Float](repeating: 0, count: d)
                            for chunkIdx in firstChunk..<endChunk {
                                let start = chunkIdx * chunkSize
                                let count = min(chunkSize, candCount - start)
                                rows.withUnsafeMutableBufferPointer { dst in
                                    guard let dstPtr = dst.baseAddress else { return }
                                    for k in 0..<count {
                                        let frameIdx = indices[start + k]
                                        EmbeddingCodec.decode(packed, into: &singleRow, offset: frameIdx * d, count: d)
                                        singleRow.withUnsafeBufferPointer { src in
                                            guard let srcPtr = src.baseAddress else { return }
                                            dstPtr.advanced(by: k * d).update(from: srcPtr, count: d)
                                        }
                                    }
                                }
                                rows.withUnsafeBufferPointer { m in
                                    guard let mPtr = m.baseAddress else { return }
                                    vDSP_mmul(mPtr, 1, qBox.ptr, 1, outBox.ptr + start, 1,
                                              vDSP_Length(count), 1, vDSP_Length(d))
                                }
                            }
                        }
                    }
                }
                var best: [Int64: Int] = [:]        // media id -> candIndices position of its best frame
                for (k, frameIdx) in candIndices.enumerated() where candScores[k] >= minScore {
                    let media = embeddings.mediaIDs[frameIdx]
                    if let j = best[media], candScores[j] >= candScores[k] { continue }
                    best[media] = k
                }
                let top = best.values.sorted { candScores[$0] > candScores[$1] }.prefix(limit)
                let topMedia = Set(top.map { embeddings.mediaIDs[candIndices[$0]] })
                var moments: [Int64: [Double]] = [:]
                for (k, frameIdx) in candIndices.enumerated() {
                    let media = embeddings.mediaIDs[frameIdx]
                    guard topMedia.contains(media), let t = embeddings.times[frameIdx], let b = best[media],
                          candScores[k] >= candScores[b] - momentMargin else { continue }
                    moments[media, default: []].append(t)
                }
                return top.map { k in
                    let i = candIndices[k]
                    let media = embeddings.mediaIDs[i]
                    return FrameHit(mediaID: media, frameID: embeddings.frameIDs[i], score: candScores[k],
                                    timeSec: embeddings.times[i], moments: (moments[media] ?? []).sorted(),
                                    people: embeddings.people[i])
                }
            }
        }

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
