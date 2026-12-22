// Paged SQLite grid helpers, hybrid search, camera offsets, and V2 model status for Postcard V2.

import Foundation
import TLELibrary
import TLEModels
import TLEStore
import TLEVision

public extension Notification.Name {
    static let postcardGridShouldReload = Notification.Name("PostcardGridShouldReload")
}

public struct PostcardGridMetadata: Sendable, Hashable {
    public let totalCount: Int
    public let yearOffsets: [YearOffset]

    public init(totalCount: Int, yearOffsets: [YearOffset]) {
        self.totalCount = totalCount
        self.yearOffsets = yearOffsets
    }

    public static let empty = PostcardGridMetadata(totalCount: 0, yearOffsets: [])
}

/// Sort mode for Screen 1 (`LibraryHomeView`), adding relevance ordering when searching.
public enum PostcardGridSort: String, Sendable, Hashable, CaseIterable, Identifiable {
    case bestMatch
    case newestFirst
    case oldestFirst

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .bestMatch: "Best match"
        case .newestFirst: "Newest first"
        case .oldestFirst: "Oldest first"
        }
    }

    public var mediaGridSort: MediaGridSort {
        switch self {
        case .bestMatch, .newestFirst: .newestFirst
        case .oldestFirst: .oldestFirst
        }
    }
}

/// Result bundle from `AppModel.searchHybrid` containing ranked/sorted grid rows and
/// per-video matched timestamps.
public struct PostcardHybridSearchResult: Sendable, Hashable {
    public let rows: [MediaGridRow]
    public let matchedMomentsByID: [Int64: [Double]]
    public let matchReasonByID: [Int64: HybridSearchMatchReason]
    public let yearOffsets: [YearOffset]

    public init(
        rows: [MediaGridRow],
        matchedMomentsByID: [Int64: [Double]],
        matchReasonByID: [Int64: HybridSearchMatchReason],
        yearOffsets: [YearOffset]
    ) {
        self.rows = rows
        self.matchedMomentsByID = matchedMomentsByID
        self.matchReasonByID = matchReasonByID
        self.yearOffsets = yearOffsets
    }

    public static let empty = PostcardHybridSearchResult(
        rows: [],
        matchedMomentsByID: [:],
        matchReasonByID: [:],
        yearOffsets: []
    )
}

/// Detected camera model paired with its media count and signed clock offset in seconds.
public struct CameraOffsetItem: Identifiable, Sendable, Hashable {
    public var id: String { cameraModel }
    public let cameraModel: String
    public let mediaCount: Int
    public let offsetSeconds: Int

    public init(cameraModel: String, mediaCount: Int, offsetSeconds: Int) {
        self.cameraModel = cameraModel
        self.mediaCount = mediaCount
        self.offsetSeconds = offsetSeconds
    }
}

/// Formats and parses signed camera clock offsets such as `+00:14`, `-05:30`, or `+01:15:30`.
public enum CameraOffsetFormatter {
    public static func format(seconds: Int) -> String {
        if seconds == 0 { return "00:00" }
        let sign = seconds < 0 ? "-" : "+"
        let absSec = abs(seconds)
        let hours = absSec / 3600
        let minutes = (absSec % 3600) / 60
        let secs = absSec % 60
        if secs != 0 {
            return String(format: "%@%02d:%02d:%02d", sign, hours, minutes, secs)
        }
        return String(format: "%@%02d:%02d", sign, hours, minutes)
    }

    /// Parses `+HH:MM`, `-HH:MM`, `HH:MM:SS`, or plain signed integer seconds (`-300`, `+90`).
    public static func parse(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var sign = 1
        var body = trimmed
        if body.hasPrefix("-") {
            sign = -1
            body.removeFirst()
        } else if body.hasPrefix("+") {
            body.removeFirst()
        }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }

        if body.contains(":") {
            let parts = body.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 || parts.count == 3,
                  let hours = Int(parts[0]), hours >= 0,
                  let minutes = Int(parts[1]), (0..<60).contains(minutes) else {
                return nil
            }
            let secs: Int
            if parts.count == 3 {
                guard let s = Int(parts[2]), (0..<60).contains(s) else { return nil }
                secs = s
            } else {
                secs = 0
            }
            let total = hours * 3600 + minutes * 60 + secs
            return total == 0 ? 0 : sign * total
        }

        guard let rawSeconds = Int(body) else { return nil }
        let total = sign * rawSeconds
        return total == 0 ? 0 : total
    }
}

/// Persistent SQLite counts for V2 indexing stages shown in `DrivesIndexingPopover`.
public struct V2PipelineStageStats: Sendable, Hashable {
    public let totalMedia: Int
    public let totalVideos: Int
    public let audioIndexedVideos: Int
    public let vlmIndexedMedia: Int
    public let mediaWithStory: Int

    public init(
        totalMedia: Int = 0,
        totalVideos: Int = 0,
        audioIndexedVideos: Int = 0,
        vlmIndexedMedia: Int = 0,
        mediaWithStory: Int = 0
    ) {
        self.totalMedia = totalMedia
        self.totalVideos = totalVideos
        self.audioIndexedVideos = audioIndexedVideos
        self.vlmIndexedMedia = vlmIndexedMedia
        self.mediaWithStory = mediaWithStory
    }

    public static let empty = V2PipelineStageStats()
}

/// Local AI model availability and storage footprint report for `SettingsView`.
public struct V2ModelStorageEntry: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let isInstalled: Bool
    public let statusText: String
    public let directoryPath: String
    public let sizeBytes: Int64?

    public init(
        id: String,
        title: String,
        subtitle: String,
        isInstalled: Bool,
        statusText: String,
        directoryPath: String,
        sizeBytes: Int64?
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.isInstalled = isInstalled
        self.statusText = statusText
        self.directoryPath = directoryPath
        self.sizeBytes = sizeBytes
    }
}

public struct V2ModelStorageReport: Sendable, Hashable {
    public let clipEntry: V2ModelStorageEntry
    public let vlmEntry: V2ModelStorageEntry
    public let whisperEntry: V2ModelStorageEntry
    public let faceEntry: V2ModelStorageEntry
    public let clipVariant: String?

    public init(
        clipEntry: V2ModelStorageEntry,
        vlmEntry: V2ModelStorageEntry,
        whisperEntry: V2ModelStorageEntry,
        faceEntry: V2ModelStorageEntry,
        clipVariant: String?
    ) {
        self.clipEntry = clipEntry
        self.vlmEntry = vlmEntry
        self.whisperEntry = whisperEntry
        self.faceEntry = faceEntry
        self.clipVariant = clipVariant
    }
}

extension AppModel {
    /// Builds a `MediaGridFilter` inheriting the active Year / Month selection from `model.filter`.
    public func makeMediaGridFilter(
        kind: MediaKindFilter = .all,
        includeHidden: Bool = false,
        gpsFilter: GPSLocationFilter = .all,
        placeID: Int64? = nil,
        query: String? = nil,
        subjectIDs: Set<Int64> = []
    ) -> MediaGridFilter {
        MediaGridFilter(
            years: filter.years,
            months: filter.months,
            kind: kind,
            includeHidden: includeHidden,
            gpsFilter: gpsFilter,
            placeID: placeID,
            query: query,
            subjectIDs: subjectIDs
        )
    }

    /// Fetches one page of grid rows from SQLite off the main actor.
    public func loadMediaPage(
        filter: MediaGridFilter,
        sort: MediaGridSort = .newestFirst,
        limit: Int = 200,
        offset: Int = 0
    ) async -> [MediaGridRow] {
        guard let store else { return [] }
        let start = ContinuousClock.now
        let rows = await Task.detached(priority: .userInitiated) {
            do {
                return try store.fetchMediaPage(filter: filter, sort: sort, limit: limit, offset: offset)
            } catch {
                PerfLog.event("GRID", "fetchMediaPage failed: \(error.localizedDescription)", warn: true)
                return []
            }
        }.value
        PerfLog.recordIfSlow(
            "AppModel.loadMediaPage",
            since: start,
            slowMs: 16,
            detail: "offset=\(offset) limit=\(limit) rows=\(rows.count)"
        )
        return rows
    }

    /// Counts matching media rows in SQLite off the main actor.
    public func countMedia(filter: MediaGridFilter) async -> Int {
        guard let store else { return 0 }
        let start = ContinuousClock.now
        let count = await Task.detached(priority: .userInitiated) {
            do {
                return try store.countMedia(filter: filter)
            } catch {
                PerfLog.event("GRID", "countMedia failed: \(error.localizedDescription)", warn: true)
                return 0
            }
        }.value
        PerfLog.recordIfSlow(
            "AppModel.countMedia",
            since: start,
            slowMs: 16,
            detail: "count=\(count)"
        )
        return count
    }

    /// Queries per-year item offsets (`year`, `firstIndex`, `count`) once per filter/sort change.
    public func loadYearOffsets(
        filter: MediaGridFilter,
        sort: MediaGridSort = .newestFirst
    ) async -> [YearOffset] {
        guard let store else { return [] }
        let start = ContinuousClock.now
        let offsets = await Task.detached(priority: .userInitiated) {
            do {
                return try store.yearOffsets(filter: filter, sort: sort)
            } catch {
                PerfLog.event("GRID", "yearOffsets failed: \(error.localizedDescription)", warn: true)
                return []
            }
        }.value
        PerfLog.recordIfSlow(
            "AppModel.loadYearOffsets",
            since: start,
            slowMs: 16,
            detail: "years=\(offsets.count)"
        )
        return offsets
    }

    /// Loads total match count and year jump offsets together in a single SQL scan off the main actor.
    public func loadGridMetadata(
        filter: MediaGridFilter,
        sort: MediaGridSort = .newestFirst
    ) async -> PostcardGridMetadata {
        guard let store else { return .empty }
        let start = ContinuousClock.now
        let metadata = await Task.detached(priority: .userInitiated) {
            do {
                let result = try store.gridMetadata(filter: filter, sort: sort)
                return PostcardGridMetadata(totalCount: result.totalCount, yearOffsets: result.yearOffsets)
            } catch {
                PerfLog.event("GRID", "gridMetadata failed: \(error.localizedDescription)", warn: true)
                return PostcardGridMetadata.empty
            }
        }.value
        PerfLog.recordIfSlow(
            "AppModel.loadGridMetadata",
            since: start,
            slowMs: 16,
            detail: "total=\(metadata.totalCount) years=\(metadata.yearOffsets.count)"
        )
        return metadata
    }

    // MARK: - Hybrid Search (FTS5 + FrameSearch)

    /// Runs `HybridSearchEngine` (`media_fts` + `FrameSearch` when loaded + `filter`) off the main
    /// actor, returning ordered `MediaGridRow`s and per-video `matchedMoments`.
    public func searchHybrid(
        query: String,
        filter: MediaGridFilter,
        sort: PostcardGridSort = .bestMatch,
        limit: Int = 400,
        frameSearchOverride: FrameSearch? = nil,
        queryEmbedderOverride: (@Sendable (String) throws -> [Float])? = nil
    ) async -> PostcardHybridSearchResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let store else { return .empty }

        let start = ContinuousClock.now
        let resolvedFrameSearch: FrameSearch?
        let resolvedEmbedder: (@Sendable (String) throws -> [Float])?
        if let frameSearchOverride {
            resolvedFrameSearch = frameSearchOverride
            resolvedEmbedder = queryEmbedderOverride
        } else if settings.visualSearchEnabled {
            resolvedFrameSearch = visualSearch?.index
            if let clipModel {
                resolvedEmbedder = { try clipModel.embed(query: $0) }
            } else {
                resolvedEmbedder = queryEmbedderOverride
            }
        } else {
            resolvedFrameSearch = nil
            resolvedEmbedder = nil
        }

        let hits = await Task.detached(priority: .userInitiated) { () -> [HybridSearchHit] in
            let engine = HybridSearchEngine(
                store: store,
                frameSearch: resolvedFrameSearch,
                queryEmbedder: resolvedEmbedder
            )
            do {
                return try engine.search(trimmed, filter: filter, limit: limit)
            } catch {
                PerfLog.event("SEARCH", "hybrid search failed: \(error.localizedDescription)", warn: true)
                return []
            }
        }.value

        guard !hits.isEmpty else {
            PerfLog.recordIfSlow(
                "AppModel.searchHybrid",
                since: start,
                slowMs: 50,
                detail: "hits=0"
            )
            return .empty
        }

        let hitIDs = hits.map(\.mediaID)
        let loaded = await loadMediaRows(ids: hitIDs)
        // Hide results whose drive isn't connected (checked concurrently so external drives don't stall).
        var rows = await Task.detached(priority: .userInitiated) {
            let count = loaded.count
            guard count > 0 else { return [MediaGridRow]() }
            let existsPtr = UnsafeMutablePointer<Bool>.allocate(capacity: count)
            existsPtr.initialize(repeating: false, count: count)
            defer { existsPtr.deallocate() }
            let workers = max(1, min(8, count))
            let chunk = (count + workers - 1) / workers
            final class Box: @unchecked Sendable {
                let ptr: UnsafeMutablePointer<Bool>
                init(_ ptr: UnsafeMutablePointer<Bool>) { self.ptr = ptr }
            }
            let box = Box(existsPtr)
            DispatchQueue.concurrentPerform(iterations: workers) { w in
                let start = w * chunk
                let end = min(count, start + chunk)
                guard start < end else { return }
                let fm = FileManager.default
                for i in start..<end {
                    box.ptr[i] = fm.fileExists(atPath: loaded[i].path)
                }
            }
            var kept: [MediaGridRow] = []
            kept.reserveCapacity(count)
            for i in 0..<count where existsPtr[i] {
                kept.append(loaded[i])
            }
            return kept
        }.value
        switch sort {
        case .bestMatch:
            break
        case .newestFirst:
            rows.sort { Self.compareRows($0, $1, newestFirst: true) }
        case .oldestFirst:
            rows.sort { Self.compareRows($0, $1, newestFirst: false) }
        }

        var momentsByID: [Int64: [Double]] = [:]
        var reasonByID: [Int64: HybridSearchMatchReason] = [:]
        for hit in hits {
            if !hit.matchedMoments.isEmpty {
                momentsByID[hit.mediaID] = hit.matchedMoments
            }
            reasonByID[hit.mediaID] = hit.matchReason
        }

        let yearOffsets = sort == .bestMatch ? [] : Self.computeYearOffsets(for: rows)
        PerfLog.recordIfSlow(
            "AppModel.searchHybrid",
            since: start,
            slowMs: 50,
            detail: "hits=\(rows.count) visual=\(resolvedFrameSearch != nil)"
        )
        return PostcardHybridSearchResult(
            rows: rows,
            matchedMomentsByID: momentsByID,
            matchReasonByID: reasonByID,
            yearOffsets: yearOffsets
        )
    }

    private nonisolated static func compareRows(_ lhs: MediaGridRow, _ rhs: MediaGridRow, newestFirst: Bool) -> Bool {
        switch (lhs.capturedLocal, rhs.capturedLocal) {
        case let (l?, r?):
            if l != r { return newestFirst ? (l > r) : (l < r) }
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            break
        }
        return newestFirst ? (lhs.id > rhs.id) : (lhs.id < rhs.id)
    }

    private nonisolated static func computeYearOffsets(for rows: [MediaGridRow]) -> [YearOffset] {
        var offsets: [YearOffset] = []
        var currentYear: Int?
        var startIndex = 0
        var count = 0

        func flush() {
            if let y = currentYear, count > 0 {
                offsets.append(YearOffset(year: y, firstIndex: startIndex, count: count))
            }
        }

        for (index, row) in rows.enumerated() {
            guard let captured = row.capturedLocal, captured.count >= 4,
                  let year = Int(captured.prefix(4)), year > 0 else {
                continue
            }
            if year == currentYear {
                count += 1
            } else {
                flush()
                currentYear = year
                startIndex = index
                count = 1
            }
        }
        flush()
        return offsets
    }

    // MARK: - Per-Camera Clock Offsets & GPS Re-Inference

    /// Lists detected cameras from `media` merged with saved entries from `camera_offsets`.
    public func loadCameraOffsets() async -> [CameraOffsetItem] {
        guard let store else { return [] }
        let queries = self.queries
        return await Task.detached(priority: .userInitiated) {
            let saved = (try? store.fetchCameraOffsets()) ?? [:]
            var countsByCamera: [String: Int] = [:]
            if let queries,
               let result = try? queries.readOnlySQL(
                   """
                   SELECT camera_model, COUNT(*) AS cnt
                   FROM media
                   WHERE camera_model IS NOT NULL AND TRIM(camera_model) != ''
                   GROUP BY camera_model
                   """,
                   limit: 500
               ) {
                for row in result.rows where row.count >= 2 {
                    if let name = row[0]?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !name.isEmpty,
                       let cnt = row[1].flatMap(Int.init) {
                        countsByCamera[name] = cnt
                    }
                }
            }

            let allCameras = Set(countsByCamera.keys).union(saved.keys)
            return allCameras.map { camera in
                CameraOffsetItem(
                    cameraModel: camera,
                    mediaCount: countsByCamera[camera] ?? 0,
                    offsetSeconds: saved[camera] ?? 0
                )
            }
            .sorted {
                if $0.mediaCount != $1.mediaCount { return $0.mediaCount > $1.mediaCount }
                return $0.cameraModel.localizedCaseInsensitiveCompare($1.cameraModel) == .orderedAscending
            }
        }.value
    }

    /// Saves a signed clock offset (in seconds) for `cameraModel` and shifts existing timestamps.
    @discardableResult
    public func updateCameraOffset(cameraModel: String, offsetSeconds: Int) async -> Bool {
        guard let store else { return false }
        let result = await Task.detached(priority: .userInitiated) {
            Result {
                try store.setCameraOffset(cameraModel: cameraModel, offsetSeconds: offsetSeconds)
            }
        }.value
        switch result {
        case .success:
            await reloadAsync()
            NotificationCenter.default.post(name: .postcardGridShouldReload, object: nil)
            return true
        case .failure(let error):
            alertMessage = "Could not update camera offset: \(error.localizedDescription)"
            return false
        }
    }

    /// Re-runs GPS inference and place clustering across the library using current camera offsets.
    @discardableResult
    public func rerunGPSInference() async -> (placeCount: Int, carried: Int)? {
        guard let service, !isScanning else { return nil }
        let scanSettings = settings.scan
        let result = await Task.detached(priority: .userInitiated) {
            Result {
                try service.rebuildPlaces(settings: scanSettings)
            }
        }.value
        switch result {
        case .success(let summary):
            await reloadAsync()
            NotificationCenter.default.post(name: .postcardGridShouldReload, object: nil)
            return summary
        case .failure(let error):
            alertMessage = "Could not re-run GPS inference: \(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - V2 Indexing Stage Stats & Local Model Inspection

    /// Reads persistent Audio & VLM indexing progress counts from SQLite for `DrivesIndexingPopover`.
    public func loadV2PipelineStageStats() async -> V2PipelineStageStats {
        guard let queries else { return .empty }
        return await Task.detached(priority: .utility) {
            guard let res = try? queries.readOnlySQL(
                """
                SELECT
                  COUNT(*) AS total_media,
                  COALESCE(SUM(CASE WHEN kind = 'video' THEN 1 ELSE 0 END), 0) AS total_videos,
                  COALESCE(SUM(CASE WHEN kind = 'video' AND audio_indexed_at IS NOT NULL THEN 1 ELSE 0 END), 0) AS audio_done,
                  COALESCE(SUM(CASE WHEN vlm_model IS NOT NULL OR story_edited = 1 THEN 1 ELSE 0 END), 0) AS vlm_done,
                  COALESCE(SUM(CASE WHEN story_text IS NOT NULL AND TRIM(story_text) != '' THEN 1 ELSE 0 END), 0) AS with_story
                FROM media
                """,
                limit: 1
            ),
            let row = res.rows.first, row.count >= 5 else {
                return .empty
            }
            return V2PipelineStageStats(
                totalMedia: row[0].flatMap(Int.init) ?? 0,
                totalVideos: row[1].flatMap(Int.init) ?? 0,
                audioIndexedVideos: row[2].flatMap(Int.init) ?? 0,
                vlmIndexedMedia: row[3].flatMap(Int.init) ?? 0,
                mediaWithStory: row[4].flatMap(Int.init) ?? 0
            )
        }.value
    }

    // MARK: - Search Placeholder Hints

    /// Builds up to ~13 search hints from the library itself: a distinctive picture tag at each top
    /// place, the commonest scene paired with each top action, and top sound labels. Every hint is a
    /// literal query (all words appear in `media_fts`), so typing it returns results.
    public func loadSearchHints() async -> [String] {
        guard let queries else { return [] }
        return await Task.detached(priority: .utility) {
            let generic = "'person','man','woman','people','trees','sky','glasses','sunglasses','clouds','cloudy sky','speech','standing','smiling','posing','sitting','holding','looking','wind_noise_microphone','music','chatter','walking','road'"
            let tagOK = "t.is_hidden = 0 AND t.label NOT IN (\(generic))"
            guard let res = try? queries.readOnlySQL(
                """
                WITH top_places AS (
                  SELECT name FROM places WHERE name IS NOT NULL
                  GROUP BY name ORDER BY SUM(media_count) DESC LIMIT 7
                ),
                place_tags AS (
                  SELECT 'place' AS kind, p.name AS key, t.label AS label,
                         ROW_NUMBER() OVER (PARTITION BY p.name ORDER BY COUNT(*) DESC) AS rn
                  FROM media m JOIN places p ON p.id = m.place_id JOIN media_tags t ON t.media_id = m.id
                  WHERE p.name IN (SELECT name FROM top_places) AND t.group_kind = 'picture' AND \(tagOK)
                  GROUP BY p.name, t.label
                ),
                top_actions AS (
                  SELECT t.label FROM media_tags t WHERE t.group_kind = 'action' AND \(tagOK)
                  GROUP BY t.label ORDER BY COUNT(*) DESC LIMIT 4
                ),
                action_tags AS (
                  SELECT 'action' AS kind, a.label AS key, t.label AS label,
                         ROW_NUMBER() OVER (PARTITION BY a.label ORDER BY COUNT(*) DESC) AS rn
                  FROM media_tags a JOIN media_tags t ON t.media_id = a.media_id AND t.group_kind = 'picture' AND \(tagOK)
                  WHERE a.group_kind = 'action' AND a.label IN (SELECT label FROM top_actions)
                  GROUP BY a.label, t.label
                ),
                sounds AS (
                  SELECT 'sound' AS kind, '' AS key, t.label AS label,
                         ROW_NUMBER() OVER (ORDER BY COUNT(*) DESC) AS rn
                  FROM media_tags t WHERE t.group_kind = 'sound' AND \(tagOK)
                  GROUP BY t.label
                )
                SELECT kind, key, label, rn FROM place_tags WHERE rn <= 6
                UNION ALL SELECT kind, key, label, rn FROM action_tags WHERE rn <= 6
                UNION ALL SELECT kind, key, label, rn FROM sounds WHERE rn <= 3
                ORDER BY 1, 2, 4
                """,
                limit: 200
            ) else { return [] }
            return Self.pickSearchHints(res.rows)
        }.value
    }

    /// Picks one hint per place/action key, preferring a tag label not used by an earlier hint.
    nonisolated static func pickSearchHints(_ rows: [[String?]]) -> [String] {
        var usedLabels = Set<String>()
        var pending: [String: [(String, String)]] = [:]
        var order: [String] = []
        var hints: [String] = []
        for row in rows where row.count >= 3 {
            guard let kind = row[0], let key = row[1], let label = row[2]?.replacingOccurrences(of: "_", with: " ") else { continue }
            if kind == "sound" { hints.append(label); continue }
            let id = kind + "|" + key
            if pending[id] == nil { order.append(id) }
            pending[id, default: []].append((key, label))
        }
        for id in order {
            let options = pending[id] ?? []
            guard let pick = options.first(where: { !usedLabels.contains($0.1) }) ?? options.first else { continue }
            usedLabels.insert(pick.1)
            hints.append(id.hasPrefix("place|") ? "\(pick.1) \(pick.0)" : "\(pick.0) \(pick.1)")
        }
        return hints.shuffled()
    }

    /// Resolves the active MobileCLIP model ID (preferring `mobileclip2-s2`, falling back to `s0`).
    public nonisolated static func activeClipModelID() -> String {
        if let located = try? ClipModelFiles.locate() {
            return located.modelID
        }
        return ClipModelFiles(directory: URL(fileURLWithPath: "/"), variant: ClipModelFiles.defaultVariant).modelID
    }

    /// Inspects on-disk storage paths and sizes for V2 local AI models (`MobileCLIP2-S2`, `Qwen3-VL`, `WhisperKit`).
    public func inspectV2ModelStorage() async -> V2ModelStorageReport {
        let selectedVLM = settings.vlmVariant
        return await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let appSupport = (try? fm.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: false
            )) ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            let modelsRoot = appSupport
                .appendingPathComponent("Postcard", isDirectory: true)
                .appendingPathComponent("Models", isDirectory: true)

            // 1. MobileCLIP (preferring MobileCLIP2-S2, falling back to S0)
            let clipEntry: V2ModelStorageEntry
            let clipVariant: String?
            if let files = try? ClipModelFiles.locate() {
                let bytes = Self.directorySizeBytes(at: files.imageModel)
                    + Self.directorySizeBytes(at: files.textModel)
                    + Self.fileSizeBytes(at: files.vocab)
                    + Self.fileSizeBytes(at: files.merges)
                let isS2 = files.modelID == ClipModelFiles.v2Variant
                clipVariant = files.modelID
                clipEntry = V2ModelStorageEntry(
                    id: "mobileclip",
                    title: "MobileCLIP2-S2 (Visual Embeddings)",
                    subtitle: isS2
                        ? "512-dim Core ML image + text encoder active"
                        : "Fallback \(files.modelID) active (export MobileCLIP2-S2 for best accuracy)",
                    isInstalled: true,
                    statusText: isS2 ? "MobileCLIP2-S2 ready" : "\(files.modelID) fallback",
                    directoryPath: files.directory.path,
                    sizeBytes: bytes > 0 ? bytes : nil
                )
            } else {
                clipVariant = nil
                let expectedDir = Self.defaultRepoModelsDirectory()?.path
                    ?? modelsRoot.appendingPathComponent("MobileCLIP", isDirectory: true).path
                clipEntry = V2ModelStorageEntry(
                    id: "mobileclip",
                    title: "MobileCLIP2-S2 (Visual Embeddings)",
                    subtitle: "Run mac_app/Scripts/export_mobileclip2.py to install Core ML weights",
                    isInstalled: false,
                    statusText: "Not installed",
                    directoryPath: expectedDir,
                    sizeBytes: nil
                )
            }

            // 2. Qwen3-VL (VLM Story)
            let vlmDir = modelsRoot.appendingPathComponent("VLM", isDirectory: true)
            let vlmSlug = selectedVLM.rawValue.replacingOccurrences(of: "/", with: "_")
            let vlmVariantDir = vlmDir.appendingPathComponent(vlmSlug, isDirectory: true)
            let vlmShortDir = vlmDir.appendingPathComponent(selectedVLM.shortName, isDirectory: true)
            let vlmBytes: Int64 = {
                for candidate in [vlmVariantDir, vlmShortDir, vlmDir] where fm.fileExists(atPath: candidate.path) {
                    let b = Self.directorySizeBytes(at: candidate)
                    if b > 0 { return b }
                }
                return 0
            }()
            let vlmInstalled = vlmBytes > 0
            let vlmEntry = V2ModelStorageEntry(
                id: "vlm",
                title: "\(selectedVLM.shortName) (VLM Story)",
                subtitle: "Generates plain-English action descriptions & tags via MLXVLM",
                isInstalled: vlmInstalled,
                statusText: vlmInstalled ? "Installed" : "Downloads on first VLM index",
                directoryPath: vlmDir.path,
                sizeBytes: vlmInstalled ? vlmBytes : nil
            )

            // 3. WhisperKit (large-v3-turbo Speech Transcription)
            let whisperDir = modelsRoot.appendingPathComponent("Whisper", isDirectory: true)
            let whisperBytes = fm.fileExists(atPath: whisperDir.path)
                ? Self.directorySizeBytes(at: whisperDir)
                : 0
            let whisperInstalled = whisperBytes > 0
            let whisperEntry = V2ModelStorageEntry(
                id: "whisper",
                title: "WhisperKit large-v3-turbo (Speech)",
                subtitle: "Local Core ML transcription for English, Hindi, and Hinglish",
                isInstalled: whisperInstalled,
                statusText: whisperInstalled ? "Installed" : "Downloads on first audio index",
                directoryPath: whisperDir.path,
                sizeBytes: whisperInstalled ? whisperBytes : nil
            )

            // 4. AuraFace (finds the user in photos)
            let faceInstalled = FaceModelFiles.isInstalled
            let faceEntry = V2ModelStorageEntry(
                id: "face",
                title: "AuraFace (Faces)",
                subtitle: "Finds you in photos. By fal, Apache 2.0 licence",
                isInstalled: faceInstalled,
                statusText: faceInstalled ? "Installed" : "Not installed",
                directoryPath: FaceModelFiles.package.deletingLastPathComponent().path,
                sizeBytes: faceInstalled ? Self.directorySizeBytes(at: FaceModelFiles.package) : FaceModelFiles.downloadBytes
            )

            return V2ModelStorageReport(
                clipEntry: clipEntry,
                vlmEntry: vlmEntry,
                whisperEntry: whisperEntry,
                faceEntry: faceEntry,
                clipVariant: clipVariant
            )
        }.value
    }

    private nonisolated static func defaultRepoModelsDirectory() -> URL? {
        var dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        for _ in 0..<6 {
            let macModels = dir.appendingPathComponent("mac_app/Models", isDirectory: true)
            if FileManager.default.fileExists(atPath: macModels.path) { return macModels }
            let directModels = dir.appendingPathComponent("Models", isDirectory: true)
            if FileManager.default.fileExists(atPath: directModels.path) { return directModels }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    private nonisolated static func fileSizeBytes(at url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
    }

    private nonisolated static func directorySizeBytes(at url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return fileSizeBytes(at: url)
        }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }
}
