import Foundation
import TLEMetadata
import TLEModels
import TLEStore

/// Fills `media.aspect` for rows that don't have it yet (headers only, no decoding).
/// Offline files are left NULL and picked up on a later run.
public enum AspectBackfill {
    /// Returns the number of rows written. `onProgress` fires about every 3000 rows and once at the end.
    @discardableResult
    public static func run(store: LibraryStore, batch: Int = 300, onProgress: (@Sendable (Int) -> Void)? = nil) async -> Int {
        var afterID: Int64 = 0
        var written = 0
        var reported = 0
        while !Task.isCancelled {
            guard let items = try? store.mediaMissingAspect(afterID: afterID, limit: batch), let last = items.last else { break }
            afterID = last.id
            var results: [(id: Int64, aspect: Double)] = []
            await withTaskGroup(of: (Int64, Double?).self) { group in
                var next = 0
                func add() {
                    guard next < items.count else { return }
                    let item = items[next]; next += 1
                    group.addTask { (item.id, await MediaDimensions.aspect(path: item.path, kind: item.kind)) }
                }
                for _ in 0..<4 { add() }
                while let (id, aspect) = await group.next() {
                    if let aspect { results.append((id, aspect)) }
                    add()
                }
            }
            try? store.setAspects(results)
            written += results.count
            if written - reported >= 3000 { reported = written; onProgress?(written) }
        }
        if written > reported { onProgress?(written) }
        return written
    }
}
