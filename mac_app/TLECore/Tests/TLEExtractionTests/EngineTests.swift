import Testing
import Foundation
import TLEModels
@testable import TLEExtraction

@Suite struct EngineTests {
    static func fixture(count: Int) throws -> (TempDir, [String]) {
        let t = try TempDir()
        var paths: [String] = []
        for i in 0..<count { paths.append(try t.touch(String(format: "d%d/IMG_%04d.jpg", i % 3, i))) }
        return (t, paths)
    }

    static func cacheFrom(_ records: [MediaRecord]) -> ExtractionCache {
        let map = Dictionary(uniqueKeysWithValues: records.map { ($0.file.path, $0) })
        return ExtractionCache { paths in paths.compactMap { map[$0] } }
    }

    @Test func endToEndCountsAndPlaces() async throws {
        let (t, paths) = try Self.fixture(count: 4)
        try t.touch("x.txt")
        let reader = FakeReader(canned: [
            paths[0]: ExtractedMetadata(coordinate: Coordinate(latitude: 10, longitude: 76), gpsSource: .metadata, captured: dt(10, 0), dateSource: .exifOriginal),
            paths[1]: ExtractedMetadata(captured: dt(10, 5), dateSource: .exifOriginal),
            paths[2]: ExtractedMetadata(captured: dt(18, 5), dateSource: .exifOriginal),
            paths[3]: .empty])
        let engine = ExtractionEngine(reader: reader)
        let r = try await engine.run(folders: [t.path])
        #expect(r.counts.total == 4 && r.counts.located == 1 && r.counts.inferred == 1 && r.counts.noLocation == 2)
        #expect(r.counts.skippedByExtension == ["txt": 1])
        #expect(r.places.count == 1 && r.places[0].mediaPaths.count == 2)
        #expect(r.records.map(\.file.path) == paths.sorted())
    }

    @Test func cacheHitsSkipReader() async throws {
        let (t, _) = try Self.fixture(count: 10)
        let reader = FakeReader()
        let first = try await ExtractionEngine(reader: reader).run(folders: [t.path])
        #expect(reader.callCount == 10)
        let engine = ExtractionEngine(reader: reader, cache: Self.cacheFrom(first.records))
        let second = try await engine.run(folders: [t.path])
        #expect(reader.callCount == 10)
        #expect(second.counts.cacheHits == 10 && second.counts.freshReads == 0)
        // touching one file's mtime/size forces exactly one re-read
        try Data(repeating: 2, count: 99).write(to: URL(fileURLWithPath: first.records[0].file.path))
        let third = try await engine.run(folders: [t.path])
        #expect(reader.callCount == 11 && third.counts.cacheHits == 9)
    }

    @Test func extractorVersionBumpForcesReread() async throws {
        let (t, _) = try Self.fixture(count: 5)
        let reader = FakeReader()
        var o1 = ExtractionOptions(); o1.extractorVersion = 1
        let first = try await ExtractionEngine(reader: reader, options: o1).run(folders: [t.path])
        var o2 = ExtractionOptions(); o2.extractorVersion = 2
        let r = try await ExtractionEngine(reader: reader, cache: Self.cacheFrom(first.records), options: o2).run(folders: [t.path])
        #expect(reader.callCount == 10 && r.counts.cacheHits == 0)
        #expect(r.records.allSatisfy { $0.extractorVersion == 2 })
    }

    @Test func concurrencyLimitRespected() async throws {
        let (t, _) = try Self.fixture(count: 40)
        let reader = FakeReader(delayMs: 5)
        var o = ExtractionOptions(); o.concurrency = 3
        _ = try await ExtractionEngine(reader: reader, options: o).run(folders: [t.path])
        #expect(reader.maxInFlight <= 3)
        #expect(reader.maxInFlight >= 2)
        #expect(reader.callCount == 40)
    }

    @Test func batchSinkSizes() async throws {
        let (t, _) = try Self.fixture(count: 25)
        let sizes = Collector<Int>()
        var o = ExtractionOptions(); o.batchSize = 10
        let engine = ExtractionEngine(reader: FakeReader(), options: o) { sizes.add($0.count) }
        _ = try await engine.run(folders: [t.path])
        #expect(sizes.all == [10, 10, 5])
    }

    @Test func cancellationFlushesPendingBatch() async throws {
        let (t, _) = try Self.fixture(count: 200)
        let reader = FakeReader(delayMs: 10)
        let flushed = Collector<Int>()
        let phases = Collector<ScanProgress.Phase>()
        var o = ExtractionOptions(); o.batchSize = 1000; o.concurrency = 2
        let engine = ExtractionEngine(reader: reader, options: o) { flushed.add($0.count) }
        let run = engine.start(folders: [t.path])
        let watcher = Task { for await p in run.progress { phases.add(p.phase) } }
        try await Task.sleep(nanoseconds: 150_000_000)
        run.cancel()
        do { _ = try await run.result; Issue.record("expected cancellation") } catch is CancellationError {}
        await watcher.value
        #expect(reader.callCount < 200)
        #expect(flushed.all.count == 1 && flushed.all[0] == reader.callCount)
        #expect(phases.all.last == .cancelled)
    }

    @Test func progressThrottledAndOrdered() async throws {
        let (t, _) = try Self.fixture(count: 300)
        let engine = ExtractionEngine(reader: FakeReader())
        let run = engine.start(folders: [t.path])
        var seen: [ScanProgress] = []
        for await p in run.progress { seen.append(p) }
        _ = try await run.result
        #expect(seen.first?.phase == .scanning && seen.last?.phase == .done)
        #expect(seen.contains { $0.phase == .clustering })
        let readingUpdates = seen.filter { $0.phase == .reading }.count
        #expect(readingUpdates <= 20)
        #expect(seen.last?.filesDone == 300)
    }

    @Test func appliesCameraOffsetsToFreshReadsOnly() async throws {
        let (t, paths) = try Self.fixture(count: 2)
        let reader = FakeReader(canned: [
            paths[0]: ExtractedMetadata(coordinate: Coordinate(latitude: 10, longitude: 76),
                                        gpsSource: .metadata,
                                        captured: dt(10, 0),
                                        dateSource: .exifOriginal,
                                        cameraModel: "Sony A7IV"),
            paths[1]: ExtractedMetadata(captured: dt(10, 50),
                                        dateSource: .exifOriginal,
                                        cameraModel: "iPhone 15 Pro"),
        ])
        var options = ExtractionOptions()
        options.cameraOffsets = ["Sony A7IV": 2400]   // +40 minutes -> 10:40, within 30 min of 10:50
        let first = try await ExtractionEngine(reader: reader, options: options).run(folders: [t.path])
        let sony = try #require(first.records.first { $0.file.path == paths[0] })
        #expect(sony.metadata.captured == dt(10, 40))
        #expect(first.inferredDetails[paths[1]]?.deltaSec == 600)

        // Second run with cache hit must NOT double-apply the offset.
        let second = try await ExtractionEngine(reader: reader, cache: Self.cacheFrom(first.records), options: options)
            .run(folders: [t.path])
        let sonyCached = try #require(second.records.first { $0.file.path == paths[0] })
        #expect(sonyCached.metadata.captured == dt(10, 40))
    }
}
