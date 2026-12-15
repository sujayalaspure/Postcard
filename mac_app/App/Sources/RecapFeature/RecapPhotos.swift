// Choosing and loading the photos for the mosaic.

import AppCore
import CoreGraphics
import Foundation
import QuickLookThumbnailing
import TLEModels

enum RecapThumbnails {
    /// A thumbnail of up to 600 px (enough for the 2400 px export), or nil if it cannot be made.
    static func image(path: String) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(fileURLWithPath: path), size: CGSize(width: 600, height: 600),
            scale: 1, representationTypes: .thumbnail)
        do {
            return try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
        } catch {
            return nil
        }
    }
}

enum RecapPhotoPicker {
    static let target = 9

    /// Up to `target` photo paths that represent the year: first one from the busiest place of
    /// each top trip, then from the top places, then more from the same places if there are
    /// not enough distinct ones. Photos only, and only files that are available right now.
    @MainActor
    static func pick(model: AppModel, data: PosterData) async -> [String] {
        var candidates: [Int64] = []
        var seen = Set<Int64>()
        func add(_ id: Int64) { if seen.insert(id).inserted { candidates.append(id) } }

        for trip in data.trips.sorted(by: { $0.mediaCount > $1.mediaCount }).prefix(6) {
            if let best = trip.stops.max(by: { $0.mediaCount < $1.mediaCount }) { add(best.placeID) }
        }
        for place in data.places.filter({ $0.photoCount > 0 }).sorted(by: { $0.photoCount > $1.photoCount }).prefix(20) {
            add(place.id)
        }
        candidates = Array(candidates.prefix(24))

        var lists: [Int64: [String]] = [:]
        await withTaskGroup(of: (Int64, [String]).self) { group in
            for id in candidates {
                group.addTask {
                    let paths = await model.loadMedia(inPlace: id).filter { $0.kind == .photo }.map(\.path)
                    return (id, paths)
                }
            }
            for await (id, paths) in group {
                lists[id] = paths
            }
        }
        if Task.isCancelled { return [] }

        var sampleCandidates: [String] = []
        var seenPaths = Set<String>()
        for fraction in [0.5, 0.2, 0.8, 0.35, 0.65] {
            for id in candidates {
                let paths = lists[id] ?? []
                guard !paths.isEmpty else { continue }
                let start = Int(Double(paths.count - 1) * fraction)
                for offset in 0..<min(paths.count, 8) {
                    let path = paths[(start + offset) % paths.count]
                    if seenPaths.insert(path).inserted {
                        sampleCandidates.append(path)
                    }
                }
            }
        }

        let availableSet = await Task.detached(priority: .userInitiated) {
            var ok = Set<String>()
            for path in sampleCandidates where FileManager.default.fileExists(atPath: path) {
                ok.insert(path)
                if ok.count >= target * 3 { break }
            }
            return ok
        }.value
        if Task.isCancelled { return [] }

        var picked: [String] = []
        var used = Set<String>()
        for fraction in [0.5, 0.2, 0.8, 0.35, 0.65] {
            for id in candidates where picked.count < target {
                let paths = lists[id] ?? []
                guard !paths.isEmpty else { continue }
                let start = Int(Double(paths.count - 1) * fraction)
                for offset in 0..<min(paths.count, 8) {
                    let path = paths[(start + offset) % paths.count]
                    if !used.contains(path), availableSet.contains(path) {
                        picked.append(path)
                        used.insert(path)
                        break
                    }
                }
            }
            if picked.count >= target { break }
        }
        return picked
    }
}
