// Scan orchestration shared by the app and the `tle` CLI:
// folders -> ExtractionEngine (cached, batched) -> LibraryStore -> library-wide place rebuild.

import Foundation
import TLEExtraction
import TLEMetadata
import TLEModels
import TLEStore

/// User-tunable scan settings (persisted by the app in the `settings` table).
public struct ScanSettings: Codable, Sendable, Hashable {
    public var clusterRadiusKm: Double = 10
    public var inferenceWindowMinutes: Int = 30
    public var concurrency: Int = 4

    public init(clusterRadiusKm: Double = 10, inferenceWindowMinutes: Int = 30, concurrency: Int = 4) {
        self.clusterRadiusKm = clusterRadiusKm
        self.inferenceWindowMinutes = inferenceWindowMinutes
        self.concurrency = concurrency
    }

    public static let settingsKey = "scan_settings"
}

public struct ScanSummary: Sendable, Hashable {
    public var counts: ExtractionCounts
    public var removedMissing: Int
    public var placeCount: Int
    public var namesCarried: Int
    public var noLocationByExtension: [String: Int]
    public var duration: TimeInterval

    /// Seconds per freshly read file (nil when everything came from the cache).
    public var secondsPerRead: Double? {
        counts.freshReads > 0 ? duration / Double(counts.freshReads) : nil
    }
}

/// A running scan: observe `progress`, await `summary`, or `cancel()`.
public struct ScanHandle: Sendable {
    public let progress: AsyncStream<ScanProgress>
    private let task: Task<ScanSummary, Error>
    private let run: ExtractionRun

    init(progress: AsyncStream<ScanProgress>, task: Task<ScanSummary, Error>, run: ExtractionRun) {
        self.progress = progress
        self.task = task
        self.run = run
    }

    /// Stops reading; in-flight files finish and everything read so far is saved.
    public func cancel() { run.cancel() }

    /// Throws `CancellationError` if cancelled.
    public var summary: ScanSummary { get async throws { try await task.value } }
}

public final class LibraryService: Sendable {
    public let store: LibraryStore

    public init(store: LibraryStore) {
        self.store = store
    }

    // MARK: Folders

    /// Adds (or refreshes) a folder with its volume identity and a bookmark so it can be
    /// recognised later even when the drive is unplugged.
    @discardableResult
    public func addFolder(url: URL) throws -> FolderRecord {
        let path = PathNormalizer.normalize(url.path)
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey])
        let bookmark = try? URL(fileURLWithPath: path).bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        return try store.addFolder(path: path, bookmark: bookmark,
                                   volumeUUID: values?.volumeUUIDString, volumeName: values?.volumeName)
    }

    /// Removes a folder and its media from the library, then rebuilds places.
    public func removeFolder(path: String, settings: ScanSettings) throws {
        try store.removeFolder(path: PathNormalizer.normalize(path))
        _ = try rebuildPlaces(settings: settings)
    }

    // MARK: Scanning

    /// Scans `folders` (all library folders when nil). Only new or changed files are read.
    /// Folders that are offline are skipped, so their cached media and places are kept.
    public func startScan(folders: [String]? = nil, settings: ScanSettings) throws -> ScanHandle {
        let existingFolders = try store.folders()
        let existingSet = Set(existingFolders.map(\.path))
        let requested = (folders ?? existingFolders.map(\.path)).map { PathNormalizer.normalize($0) }
        for root in requested where !existingSet.contains(root) {
            try store.addFolder(path: root)
        }
        let roots = requested.filter { FileManager.default.fileExists(atPath: $0) }
        let rootsByLengthDesc = roots.sorted { $0.count > $1.count }

        var options = ExtractionOptions()
        options.concurrency = settings.concurrency
        options.clusterRadiusKm = settings.clusterRadiusKm
        options.inferenceWindowMinutes = settings.inferenceWindowMinutes
        options.clusterAndInfer = false
        options.cameraOffsets = try store.fetchCameraOffsets()

        let store = self.store
        let cache = ExtractionCache { paths in try store.records(paths: paths).map(Self.strippingInferred) }
        let sink: RecordBatchSink = { batch in
            var byRoot: [String: [MediaRecord]] = [:]
            for record in batch {
                let root = rootsByLengthDesc.first { record.file.path.hasPrefix($0 + "/") }
                    ?? record.file.folderPath
                byRoot[root, default: []].append(record)
            }
            for (root, records) in byRoot { try store.upsertMedia(records, folderPath: root) }
        }
        let engine = ExtractionEngine(reader: CompositeReader(), cache: cache, options: options, batchSink: sink)
        let run = engine.start(folders: roots)

        let task = Task { () throws -> ScanSummary in
            let result = try await run.result
            let present = Set(result.records.map(\.file.path))
            var removed = 0
            for root in roots { removed += try store.removeMedia(missingFrom: present, underFolder: root) }
            let rebuilt = try self.rebuildPlacesWithStats(settings: settings)
            for root in roots {
                try store.updateFolder(path: root, bookmark: nil, volumeUUID: nil, volumeName: nil, lastScanAt: Date())
            }
            var noLocation: [String: Int] = [:]
            for r in result.records where r.effectiveCoordinate == nil && rebuilt.inferred[r.file.path] == nil {
                noLocation[r.file.fileExtension, default: 0] += 1
            }
            var counts = result.counts
            counts.inferred = rebuilt.inferred.count
            counts.noLocation = max(0, counts.total - counts.located - counts.inferred)
            return ScanSummary(counts: counts, removedMissing: removed, placeCount: rebuilt.placeCount,
                               namesCarried: rebuilt.carried, noLocationByExtension: noLocation, duration: result.duration)
        }
        return ScanHandle(progress: run.progress, task: task, run: run)
    }

    /// Re-runs inference and clustering over the whole library (all folders, including offline
    /// ones) and replaces the places table. Returns (place count, names carried over).
    @discardableResult
    public func rebuildPlaces(settings: ScanSettings) throws -> (Int, Int) {
        let r = try rebuildPlacesWithStats(settings: settings)
        return (r.placeCount, r.carried)
    }

    private func rebuildPlacesWithStats(settings: ScanSettings) throws -> (placeCount: Int, carried: Int, inferred: [String: Coordinate]) {
        let all = try store.allRecords(underFolders: store.folders().map(\.path)).map(Self.strippingInferred)
        let inferredDetails = GPSInference.inferDetailed(records: all, windowMinutes: settings.inferenceWindowMinutes,
                                                         radiusKm: settings.clusterRadiusKm)
        let inferred = inferredDetails.mapValues(\.coordinate)
        let places = PlaceBuilder.build(records: all, inferred: inferred, radiusKm: settings.clusterRadiusKm)
        let carried = try store.replacePlaces(places, inferredDetails: inferredDetails)
        return (places.count, carried, inferred)
    }

    /// Cached rows carry inferred coordinates from the last rebuild. They are not real GPS, so
    /// strip them before they feed inference (or anchor other files) again.
    public static func strippingInferred(_ record: MediaRecord) -> MediaRecord {
        guard record.metadata.gpsSource == .inferred else { return record }
        var copy = record
        copy.metadata.coordinate = nil
        copy.metadata.gpsSource = nil
        return copy
    }
}
