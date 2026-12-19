// Natural-language search inside photos and videos ("me standing on a road"): types, query
// parsing, and the AppModel actions that run the background indexer and the search.
//
// The heavy lifting lives in TLECore (TLEVision + VisualIndexer); this file only schedules it
// and turns results into something the UI can show.

import AppKit
import Foundation
import TLELibrary
import TLEModels
import TLEStore
import TLEVision

/// One search hit: a photo, or the best-matching moment of a video.
public struct Moment: Identifiable, Sendable, Hashable {
    public var id: Int64 { mediaID }
    public let mediaID: Int64
    public let path: String
    public let kind: MediaKind
    public let score: Float
    /// Best-matching second in a video; nil for photos.
    public let timeSec: Double?
    /// Other strong moments of the same video, sorted by time (includes `timeSec`).
    public let moments: [Double]
    public let captured: LocalDateTime?
    public let placeID: Int64?
    public let placeName: String?
    public let people: Int
    public let tags: [String]

    public var isVideo: Bool { kind == .video }
    public var fileName: String { (path as NSString).lastPathComponent }

    init(_ r: VisualSearchService.Result) {
        mediaID = r.media.id; path = r.media.path; kind = r.media.kind; score = r.hit.score
        timeSec = r.hit.timeSec; moments = r.hit.moments; captured = r.media.captured
        placeID = r.media.placeID; placeName = r.media.placeName; people = r.hit.people
        tags = r.tags.prefix(4).map { $0.label.replacingOccurrences(of: "_", with: " ") }
    }

    /// "0:05", "1:02:10".
    public static func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// The moment player sheet: a list of results and which one is showing.
public struct MomentPlayback: Identifiable, Sendable, Hashable {
    public let id = UUID()
    public var moments: [Moment]
    public var index: Int
    public var current: Moment { moments[index] }
}

/// Background indexing progress, for the toolbar.
public struct VisualIndexState: Sendable, Hashable {
    public var done: Int
    public var total: Int
    public var frames: Int
    public var failed: Int
    public var filesPerSecond: Double
}

/// Search-index progress of one library folder, for the sidebar.
public struct FolderIndexCount: Sendable, Hashable {
    public var total: Int
    public var indexed: Int
    public var isComplete: Bool { indexed >= total }
}

/// Whether natural-language search can run right now.
public enum VisualSearchStatus: Sendable, Hashable {
    case off
    case loading
    case ready(frames: Int)
    case modelsMissing(String)
    case failed(String)

    public var isReady: Bool { if case .ready = self { true } else { false } }
}

/// A query split into what to look for and where/when: "beach in Gokarna", "sunset Dec 2025".
public struct MomentQuery: Sendable, Hashable {
    public var visual: String
    public var placeIDs: [Int64]?
    public var fromLocal: String?
    public var toLocal: String?
    /// Human-readable scope ("in Gokarna", "Dec 2025") or nil.
    public var scope: String?

    /// Recognises a trailing " in <place name>" and a trailing or leading date ("Dec 2025",
    /// "2025-05-03"). Anything not recognised stays part of the visual query.
    public static func parse(_ raw: String, places: [PlaceSummary]) -> MomentQuery {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var q = MomentQuery(visual: text)
        var scopes: [String] = []

        // Date at the end ("… dec 2025") or start ("2025 …"): try the longest suffix/prefix first.
        let words = text.split(separator: " ").map(String.init)
        dateSearch: for n in stride(from: min(3, words.count - 1), through: 1, by: -1) {
            for (part, rest) in [(words.suffix(n), words.dropLast(n)), (words.prefix(n), words.dropFirst(n))] {
                guard let date = DateQuery.parse(part.joined(separator: " ")) else { continue }
                switch date {
                case .day(let d):
                    q.fromLocal = d.dayKey; q.toLocal = d.dayKey
                case .month(let year, let month):
                    guard let year else { continue }      // a bare month ("may") is too ambiguous
                    if let month {
                        q.fromLocal = String(format: "%04d-%02d", year, month); q.toLocal = q.fromLocal
                    } else {
                        q.fromLocal = String(year); q.toLocal = String(year)
                    }
                }
                scopes.append(part.joined(separator: " "))
                var remaining = rest.joined(separator: " ")
                for suffix in [" in", " on", " from", " during"] where remaining.lowercased().hasSuffix(suffix) {
                    remaining.removeLast(suffix.count)
                }
                text = remaining
                break dateSearch
            }
        }

        // " in <place>" at the end, matched against place names and countries.
        let lower = text.lowercased()
        if let range = lower.range(of: " in ", options: .backwards) {
            let name = String(lower[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if name.count >= 3 {
                let hits = places.filter { p in
                    (p.name?.lowercased().contains(name) ?? false) || (p.country?.lowercased() == name)
                }
                if !hits.isEmpty {
                    q.placeIDs = hits.map(\.id)
                    scopes.insert("in " + String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces), at: 0)
                    text = String(text[..<range.lowerBound])
                }
            }
        }
        q.visual = text.trimmingCharacters(in: .whitespacesAndNewlines)
        q.scope = scopes.isEmpty ? nil : scopes.joined(separator: " · ")
        return q
    }

    var hasScope: Bool { placeIDs != nil || fromLocal != nil }
}

// MARK: - AppModel actions

extension AppModel {
    /// Results below this similarity are noise (unrelated frames score about 0.10–0.14).
    nonisolated static let momentMinScore: Float = 0.16

    /// Loads the MobileCLIP model once (it takes a moment the first time, while Core ML compiles it).
    func loadClipModel() async -> ClipModel? {
        if let clipModel { return clipModel }
        if let task = clipModelTask { return await task.value }
        visualSearchStatus = .loading
        let task = Task.detached(priority: .utility) { () -> Result<ClipModel, Error> in
            Result { try ClipModel(files: try ClipModelFiles.locate()) }
        }
        let wrapped = Task { () -> ClipModel? in
            switch await task.value {
            case .success(let m): return m
            case .failure(let error):
                await MainActor.run {
                    self.visualSearchStatus = error is ClipModelError ? .modelsMissing(String(describing: error))
                                                                      : .failed(error.localizedDescription)
                }
                return nil
            }
        }
        clipModelTask = wrapped
        let model = await wrapped.value
        clipModel = model
        clipModelTask = nil
        return model
    }

    /// Re-reads the stored frame embeddings so new index rows become searchable.
    func refreshVisualSearch() async {
        guard settings.visualSearchEnabled, let store, let model = await loadClipModel() else { return }
        let result = await Task.detached(priority: .utility) { Result { try VisualSearchService(store: store, model: model) } }.value
        switch result {
        case .success(let service):
            visualSearch = service
            visualSearchStatus = .ready(frames: service.frameCount)
        case .failure(let error):
            visualSearchStatus = .failed(error.localizedDescription)
        }
    }

    /// Indexes new and changed media in the background (if enabled and no scan is running).
    /// Called at launch, after every scan, and when a drive is mounted.
    public func startVisualIndexIfEnabled() {
        guard settings.visualSearchEnabled, !isScanning, visualIndexTask == nil, let store else { return }
        visualIndexTask = Task { [weak self] in
            var shouldChainPostcardStages = false
            defer {
                self?.visualIndexTask = nil
                self?.visualIndexState = nil
                self?.isVisualIndexing = false
                let chain = shouldChainPostcardStages && self?.shouldRunPostcardStagesAfterVisual == true
                self?.shouldRunPostcardStagesAfterVisual = false
                if chain {
                    self?.startPostcardStagesBCIfNeeded()
                }
            }
            guard let self else { return }
            guard let model = await self.loadClipModel() else {
                shouldChainPostcardStages = !Task.isCancelled
                return
            }
            if self.visualSearch == nil { await self.refreshVisualSearch() }

            let indexer = VisualIndexer(store: store, analyzer: MediaAnalyzer(model: model), concurrency: 3)
            // Only files whose drive is connected; the rest are picked up when it's plugged in.
            let pending = await Task.detached(priority: .utility) {
                ((try? indexer.pending()) ?? []).filter { FileManager.default.fileExists(atPath: $0.file.path) }.count
            }.value
            guard pending > 0, !Task.isCancelled else {
                shouldChainPostcardStages = !Task.isCancelled
                return
            }
            self.isVisualIndexing = true
            self.visualIndexState = VisualIndexState(done: 0, total: pending, frames: 0, failed: 0, filesPerSecond: 0)

            let (updates, continuation) = AsyncStream.makeStream(of: VisualIndexProgress.self, bufferingPolicy: .bufferingNewest(1))
            let work = Task.detached(priority: .utility) {
                defer { continuation.finish() }
                _ = try? await indexer.run { continuation.yield($0) }
            }
            await withTaskCancellationHandler {
                var lastRefresh = 0, lastCounts = 0
                for await p in updates {
                    if p.done - lastCounts >= 25 {        // sidebar folder progress
                        lastCounts = p.done
                        await self.refreshFolderIndexCounts()
                    }
                    // Offline files are skipped, so count them out of the total.
                    self.visualIndexState = VisualIndexState(done: p.done - p.offline, total: max(pending, p.done - p.offline),
                                                             frames: p.frames, failed: p.failed, filesPerSecond: p.filesPerSecond)
                    if p.done - lastRefresh >= 2_000 {    // periodically make new results searchable while indexing
                        lastRefresh = p.done
                        await self.refreshVisualSearch()
                    }
                }
            } onCancel: {
                work.cancel()
            }
            await self.refreshVisualSearch()
            await self.refreshFolderIndexCounts()
            self.startAutoPlaceCoversIfEnabled()
            shouldChainPostcardStages = !Task.isCancelled
        }
    }

    public func cancelVisualIndex() {
        shouldRunPostcardStagesAfterVisual = false
        visualIndexTask?.cancel()
    }

    /// Called when the setting changes.
    func visualSearchSettingChanged(enabled: Bool) {
        if enabled {
            startVisualIndexIfEnabled()
            if visualIndexTask == nil { Task { await refreshVisualSearch() } }
        } else {
            cancelVisualIndex()
            visualSearch = nil
            visualSearchStatus = .off
        }
    }

    /// Index counts for Settings.
    public func visualIndexStatus() async -> VisualIndexStatus? {
        guard let store else { return nil }
        let modelID = ClipModelFiles(directory: URL(fileURLWithPath: "/"), variant: ClipModelFiles.defaultVariant).modelID
        return await Task.detached(priority: .utility) { try? store.visualIndexStatus(model: modelID) }.value
    }

    /// Re-reads per-folder index counts (cheap: one grouped query).
    public func refreshFolderIndexCounts() async {
        guard let store else { return }
        let modelID = ClipModelFiles(directory: URL(fileURLWithPath: "/"), variant: ClipModelFiles.defaultVariant).modelID
        let counts = await Task.detached(priority: .utility) { (try? store.visualIndexCounts(model: modelID)) ?? [:] }.value
        folderIndexCounts = counts.mapValues { FolderIndexCount(total: $0.total, indexed: $0.indexed) }
    }

    /// Searches inside photos and videos. Returns [] when the feature is off, not ready, or the
    /// query is too short to mean anything.
    public func searchMoments(_ raw: String) async -> (moments: [Moment], query: MomentQuery) {
        let query = MomentQuery.parse(raw, places: places)
        guard settings.visualSearchEnabled, let service = visualSearch, let store,
              query.visual.count >= 3, DateQuery.parse(query.visual) == nil else { return ([], query) }
        let start = ContinuousClock.now
        let result = await Task.detached(priority: .userInitiated) { () -> [Moment] in
            var filter = FrameSearchFilter()
            if query.hasScope {
                filter.mediaIDs = try? store.mediaIDs(fromLocal: query.fromLocal, toLocal: query.toLocal, inPlaces: query.placeIDs)
            }
            let results = (try? service.search(query.visual, limit: 12, minScore: Self.momentMinScore, filter: filter)) ?? []
            // Hide results whose drive isn't connected.
            return results.map(Moment.init).filter { FileManager.default.fileExists(atPath: $0.path) }
        }.value
        PerfLog.recordIfSlow("AppModel.searchMoments", since: start, slowMs: 0,
                             detail: "len=\(raw.count) hits=\(result.count)")
        return (result, query)
    }

    /// Opens the moment player on `moments[index]`, preserving the active search behind it.
    public func play(_ moments: [Moment], at index: Int) {
        guard moments.indices.contains(index) else { return }
        PerfLog.event("SEARCH", "play moment index=\(index)/\(moments.count)")
        momentPlayback = MomentPlayback(moments: moments, index: index)
    }

    /// Selects the place a moment belongs to on the map.
    public func showOnMap(_ moment: Moment) {
        guard let id = moment.placeID, let place = places.first(where: { $0.id == id }) else {
            alertMessage = "This file has no location, so it isn't on the map."
            return
        }
        momentPlayback = nil
        showSearch = false
        if !filter.matches(month: place.month) { filter = PlaceFilter() }
        showTripsPanel = false
        selectedPlaceID = id
    }

    /// Starts indexing a few seconds after a drive is mounted (lets Spotlight/Finder settle).
    func observeDriveMounts() {
        mountObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                self?.startVisualIndexIfEnabled()
                self?.startAutoPlaceCoversIfEnabled()
            }
        }
    }
}
