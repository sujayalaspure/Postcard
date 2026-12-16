import Foundation
import TLEModels

// MARK: - Configuration

/// Supplies previously extracted records so unchanged files are not re-read.
public struct ExtractionCache: Sendable {
    /// Called in chunks with absolute paths; returns the cached record for every path it knows.
    /// The engine reuses a record only if its `file.size`, `file.mtime` and `extractorVersion`
    /// all match the current file / engine version.
    public var cachedRecords: @Sendable ([String]) async throws -> [MediaRecord]

    public init(cachedRecords: @escaping @Sendable ([String]) async throws -> [MediaRecord]) {
        self.cachedRecords = cachedRecords
    }

    /// No cache: every file is read.
    public static let none = ExtractionCache { _ in [] }
}

/// Receives freshly read records, every `batchSize` records and once more at the end
/// (also on cancellation), so a store can persist incrementally.
public typealias RecordBatchSink = @Sendable ([MediaRecord]) async throws -> Void

public struct ExtractionOptions: Sendable {
    /// Maximum metadata reads in flight at once. 4 suits USB hard drives.
    public var concurrency: Int = 4
    public var extractorVersion: Int = currentExtractorVersion
    /// GPS inference window; 0 disables inference.
    public var inferenceWindowMinutes: Int = 30
    /// Cluster radius, also the "neighbours agree" threshold for inference.
    public var clusterRadiusKm: Double = 10
    /// Fresh records per sink call.
    public var batchSize: Int = 500
    /// Minimum seconds between `.reading` progress updates (phase changes always emit).
    public var progressInterval: Double = 0.1
    /// When false, skips GPS inference and place clustering (used when caller rebuilds library-wide).
    public var clusterAndInfer: Bool = true
    /// Per-camera clock offsets in seconds (keyed by `ExtractedMetadata.cameraModel`), applied to
    /// freshly extracted capture timestamps before inference/clustering.
    public var cameraOffsets: [String: Int] = [:]

    public init() {}
}

// MARK: - Result

public struct ExtractionCounts: Sendable, Hashable {
    public var total = 0
    /// Records with a coordinate from metadata (EXIF, QuickTime, SRT, exiftool).
    public var located = 0
    /// Records that borrowed a coordinate by time proximity.
    public var inferred = 0
    public var noLocation = 0
    public var cacheHits = 0
    /// Files read from disk this run.
    public var freshReads = 0
    /// Non-media files skipped, by lowercase extension.
    public var skippedByExtension: [String: Int] = [:]
}

public struct ExtractionResult: Sendable {
    /// All records (cached + fresh), sorted by path.
    public var records: [MediaRecord]
    /// path -> borrowed coordinate, for files without their own GPS.
    public var inferred: [String: Coordinate]
    /// path -> borrowed coordinate + anchor path + delta seconds.
    public var inferredDetails: [String: InferredLocation]
    public var places: [PlaceRecord]
    public var counts: ExtractionCounts
    public var duration: TimeInterval
}

/// Handle for a scan started with `ExtractionEngine.start`.
public struct ExtractionRun: Sendable {
    public let progress: AsyncStream<ScanProgress>
    public let task: Task<ExtractionResult, Error>
    public func cancel() { task.cancel() }
    public var result: ExtractionResult { get async throws { try await task.value } }
}

// MARK: - Engine

/// Runs a scan end to end: walk folders, reuse cached records, read the rest with bounded
/// concurrency, infer GPS, cluster into places.
///
/// Typical use:
/// ```swift
/// let engine = ExtractionEngine(reader: reader, cache: cache, batchSink: { try await store.upsert($0) })
/// let run = engine.start(folders: paths)
/// for await p in run.progress { ui.update(p) }
/// let result = try await run.result
/// ```
/// Cancel with `run.cancel()` (or by cancelling the task that called `run`). Cancellation stops
/// issuing reads, waits for the (at most `concurrency`) in-flight reads, flushes the pending
/// batch to the sink, emits `.cancelled`, then throws `CancellationError`.
public final class ExtractionEngine: Sendable {
    private let reader: any MetadataReader
    private let cache: ExtractionCache
    private let options: ExtractionOptions
    private let batchSink: RecordBatchSink

    public init(reader: any MetadataReader, cache: ExtractionCache = .none,
                options: ExtractionOptions = ExtractionOptions(),
                batchSink: @escaping RecordBatchSink = { _ in }) {
        self.reader = reader
        self.cache = cache
        self.options = options
        self.batchSink = batchSink
    }

    /// Starts a scan in an unstructured task and returns its progress stream and result.
    public func start(folders: [String]) -> ExtractionRun {
        let (stream, continuation) = AsyncStream<ScanProgress>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let task = Task { try await self.run(folders: folders, progress: continuation) }
        return ExtractionRun(progress: stream, task: task)
    }

    /// Runs a scan in the caller's task. If `progress` is given, updates are yielded to it
    /// (throttled to `options.progressInterval`) and it is finished when the run ends.
    public func run(folders: [String],
                    progress: AsyncStream<ScanProgress>.Continuation? = nil) async throws -> ExtractionResult {
        defer { progress?.finish() }
        let clock = ContinuousClock()
        let start = clock.now
        func seconds(_ d: Duration) -> Double {
            Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        }
        var counts = ExtractionCounts()
        var lastEmit = start - .seconds(1)
        func emit(_ p: ScanProgress, force: Bool = false) {
            guard let progress else { return }
            let now = clock.now
            if force || seconds(now - lastEmit) >= options.progressInterval {
                lastEmit = now
                progress.yield(p)
            }
        }

        do {
            // 1. scan
            emit(ScanProgress(phase: .scanning), force: true)
            try Task.checkCancellation()
            let scan = try FolderScanner.scan(roots: folders)
            counts.skippedByExtension = scan.skippedByExtension
            let files = scan.files
            let total = files.count

            // 2. cache lookup
            var records: [String: MediaRecord] = [:]
            var toRead: [MediaFile] = []
            var cached: [String: MediaRecord] = [:]
            var i = 0
            while i < files.count {
                try Task.checkCancellation()
                let chunk = files[i..<min(i + 900, files.count)].map(\.path)
                for r in try await cache.cachedRecords(chunk) { cached[r.file.path] = r }
                i += 900
            }
            for f in files {
                if let c = cached[f.path], c.file.size == f.size, c.file.mtime == f.mtime,
                   c.extractorVersion == options.extractorVersion {
                    records[f.path] = c
                    counts.cacheHits += 1
                } else {
                    toRead.append(f)
                }
            }
            cached.removeAll()

            // 3. read with bounded concurrency
            let readStart = clock.now
            var done = counts.cacheHits
            func readingProgress(_ folder: String?) -> ScanProgress {
                let el = seconds(clock.now - readStart)
                return ScanProgress(phase: .reading, filesTotal: total, filesDone: done,
                                    cacheHits: counts.cacheHits, currentFolder: folder,
                                    filesPerSecond: el > 0 ? Double(counts.freshReads) / el : 0)
            }
            emit(readingProgress(nil), force: true)

            var batch: [MediaRecord] = []
            func flush() async throws {
                guard !batch.isEmpty else { return }
                let out = batch
                batch.removeAll(keepingCapacity: true)
                try await batchSink(out)
            }
            var cancelled = false
            var sinkError: Error?

            await withTaskGroup(of: (Int, ExtractedMetadata).self) { group in
                var next = 0
                var inFlight = 0
                let limit = max(1, options.concurrency)
                let reader = self.reader
                func launch() {
                    let idx = next, file = toRead[idx]
                    next += 1; inFlight += 1
                    group.addTask { (idx, await reader.read(file)) }
                }
                while inFlight > 0 || next < toRead.count {
                    if !cancelled, sinkError == nil, Task.isCancelled { cancelled = true }
                    while !cancelled, sinkError == nil, inFlight < limit, next < toRead.count { launch() }
                    guard let (idx, meta) = await group.next() else { break }
                    inFlight -= 1
                    let file = toRead[idx]
                    var adjustedMeta = meta
                    if let camera = adjustedMeta.cameraModel,
                       let offset = options.cameraOffsets[camera], offset != 0,
                       let captured = adjustedMeta.captured {
                        adjustedMeta.captured = captured.adding(seconds: offset)
                    }
                    let rec = MediaRecord(file: file, metadata: adjustedMeta, extractorVersion: options.extractorVersion)
                    records[file.path] = rec
                    batch.append(rec)
                    counts.freshReads += 1
                    done += 1
                    emit(readingProgress(file.folderPath))
                    if batch.count >= options.batchSize, sinkError == nil {
                        do { try await flush() } catch { sinkError = error; group.cancelAll() }
                    }
                }
            }
            if let sinkError { throw sinkError }
            try await flush()   // also runs when cancelled: keep what was read
            if cancelled || Task.isCancelled { throw CancellationError() }
            emit(readingProgress(nil), force: true)

            // 4. infer + cluster
            let all = records.values.sorted { $0.file.path < $1.file.path }
            let inferred: [String: Coordinate]
            let inferredDetails: [String: InferredLocation]
            let places: [PlaceRecord]
            if options.clusterAndInfer {
                emit(ScanProgress(phase: .clustering, filesTotal: total, filesDone: total,
                                  cacheHits: counts.cacheHits), force: true)
                inferredDetails = GPSInference.inferDetailed(records: all, windowMinutes: options.inferenceWindowMinutes,
                                                             radiusKm: options.clusterRadiusKm)
                inferred = inferredDetails.mapValues(\.coordinate)
                places = PlaceBuilder.build(records: all, inferred: inferred, radiusKm: options.clusterRadiusKm)
            } else {
                inferredDetails = [:]
                inferred = [:]
                places = []
            }
            counts.total = all.count
            counts.located = all.reduce(0) { $0 + ($1.effectiveCoordinate != nil ? 1 : 0) }
            counts.inferred = inferred.count
            counts.noLocation = counts.total - counts.located - counts.inferred

            emit(ScanProgress(phase: .done, filesTotal: total, filesDone: total,
                              cacheHits: counts.cacheHits), force: true)
            return ExtractionResult(records: all, inferred: inferred, inferredDetails: inferredDetails,
                                    places: places, counts: counts, duration: seconds(clock.now - start))
        } catch is CancellationError {
            emit(ScanProgress(phase: .cancelled, cacheHits: counts.cacheHits), force: true)
            throw CancellationError()
        }
    }
}
