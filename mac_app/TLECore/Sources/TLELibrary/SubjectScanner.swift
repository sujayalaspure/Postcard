// Scans photos for faces or object crops, then matches them against what the user tagged.
// Runs only when asked. Cancelling keeps what was scanned; offline files are picked up next time.

import CoreGraphics
import Foundation
import TLEModels
import TLEStore
import TLEVision

public struct SubjectScanSummary: Sendable, Hashable {
    public var scanned = 0
    public var offline = 0
    public var failed = 0
}

public enum SubjectScanner {
    private static let concurrency = 3
    private static let writeBatch = 25
    /// Photos looked at per thing: enough to hold every photo of a common object in a large library.
    private static let objectCandidateLimit = 2_000

    /// Photos whose indexed embedding is closest to the tagged crops or to the thing's name.
    public static func likelyPhotos(store: LibraryStore, index: FrameSearch, model: ClipModel, subject: Subject) throws -> Set<Int64> {
        var filter = FrameSearchFilter()
        filter.mediaIDs = try store.mediaIDs(kind: .photo)
        var queries = try store.subjectEmbeddings(subjectID: subject.id, states: [.example, .confirmed]).map(EmbeddingCodec.decode)
        // Many confirmed photos look alike; a few are enough to find candidates.
        queries = Array(queries.prefix(12))
        if !subject.name.isEmpty { queries.append(try model.embed(query: subject.name)) }
        var ids = Set<Int64>()
        for q in queries { ids.formUnion(index.search(q, limit: objectCandidateLimit, filter: filter).map(\.mediaID)) }
        return ids
    }

    /// Scans every photo in `candidates` whose drive is connected. `analyze` returns the embeddings in one image.
    public static func scan(
        store: LibraryStore, kind: RegionKind, candidates: [VisualIndexCandidate],
        analyze: @escaping @Sendable (CGImage) throws -> [[Float]],
        progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void
    ) async throws -> SubjectScanSummary {
        let online = candidates.filter { FileManager.default.fileExists(atPath: $0.file.path) }
        var summary = SubjectScanSummary()
        summary.offline = candidates.count - online.count
        var pending: [(candidate: VisualIndexCandidate, embeddings: [Data])] = []
        progress(0, online.count)
        do {
            try await withThrowingTaskGroup(of: (VisualIndexCandidate, [Data]?).self) { group in
                var next = 0
                func launch() {
                    guard next < online.count else { return }
                    let c = online[next]
                    next += 1
                    group.addTask {
                        do {
                            let image = try await SubjectMatcher.loadPhoto(c.file)
                            return (c, try autoreleasepool { try analyze(image).map(EmbeddingCodec.encode) })
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            return (c, nil)
                        }
                    }
                }
                for _ in 0..<concurrency { launch() }
                while let (c, embeddings) = try await group.next() {
                    if let embeddings {
                        summary.scanned += 1
                        pending.append((c, embeddings))
                    } else if FileManager.default.fileExists(atPath: c.file.path) {
                        // Unreadable: remember it as empty so it isn't retried until the file changes.
                        summary.failed += 1
                        pending.append((c, []))
                    } else {
                        summary.offline += 1    // the drive was unplugged mid-scan
                    }
                    if pending.count >= writeBatch {
                        try store.saveRegions(pending, kind: kind)
                        pending.removeAll(keepingCapacity: true)
                    }
                    progress(summary.scanned + summary.failed, online.count)
                    try Task.checkCancellation()
                    launch()
                }
            }
            try store.saveRegions(pending, kind: kind)
        } catch {
            try? store.saveRegions(pending, kind: kind)
            throw error
        }
        return summary
    }

    /// Matches a subject against everything scanned so far.
    public static func rematch(store: LibraryStore, subjectID: Int64) throws {
        try store.rematchSubject(id: subjectID) { kind, yes, no in
            let yes = yes.map(EmbeddingCodec.decode), no = no.map(EmbeddingCodec.decode)
            return { SubjectMatcher.score(EmbeddingCodec.decode($0), yes: yes, no: no, threshold: kind.matchThreshold) }
        }
    }
}
