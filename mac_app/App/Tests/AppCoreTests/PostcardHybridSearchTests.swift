import Foundation
import Testing
import TLEModels
import TLEStore
import TLEVision
@testable import AppCore

private func makeHybridTestDBURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tle-app-hybrid-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("library.sqlite")
}

private func makeNormalizedEmbedding(_ values: [Float]) -> [Float] {
    EmbeddingCodec.normalized(values)
}

@Suite struct PostcardHybridSearchTests {
    @Test func appSettingsVLMVariantTolerantDecodeAndRoundTrip() throws {
        let legacyJSON = #"{"uiVersion":"v2"}"#
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        #expect(legacy.uiVersion == .v2)
        #expect(legacy.vlmVariant == .qwen3VL4B)

        let unknownJSON = #"{"vlmVariant":"mlx-community/Unknown-VLM"}"#
        let fallback = try JSONDecoder().decode(AppSettings.self, from: Data(unknownJSON.utf8))
        #expect(fallback.vlmVariant == .qwen3VL4B)

        var settings = AppSettings()
        settings.vlmVariant = .qwen3VL2B
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: encoded)
        #expect(decoded.vlmVariant == .qwen3VL2B)
    }

    @Test func cameraOffsetFormatterFormatsAndParsesSignedOffsets() {
        #expect(CameraOffsetFormatter.format(seconds: 0) == "00:00")
        #expect(CameraOffsetFormatter.format(seconds: 840) == "+00:14")
        #expect(CameraOffsetFormatter.format(seconds: -19800) == "-05:30")
        #expect(CameraOffsetFormatter.format(seconds: 3665) == "+01:01:05")

        #expect(CameraOffsetFormatter.parse("00:00") == 0)
        #expect(CameraOffsetFormatter.parse("+00:14") == 840)
        #expect(CameraOffsetFormatter.parse("-05:30") == -19800)
        #expect(CameraOffsetFormatter.parse("+1:01:05") == 3665)
        #expect(CameraOffsetFormatter.parse("-300") == -300)
        #expect(CameraOffsetFormatter.parse("invalid") == nil)
        #expect(CameraOffsetFormatter.parse("+00:75") == nil)
    }

    @Test @MainActor func hybridSearchBlendsFTSAndVisualPropagatesMomentsAndSorts() async throws {
        let dbURL = makeHybridTestDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        let store = try LibraryStore(url: dbURL)
        // Search hides files that aren't on disk, so the fixtures must exist (except the offline one).
        let goa = dbURL.deletingLastPathComponent().appendingPathComponent("goa").path
        try FileManager.default.createDirectory(atPath: goa, withIntermediateDirectories: true)
        for name in ["menu_photo.jpg", "sunset_ride.mp4", "old_cliff.jpg", "hidden_clip.mp4"] {
            FileManager.default.createFile(atPath: goa + "/" + name, contents: Data())
        }
        try store.addFolder(path: goa)

        let files = [
            MediaFile(path: goa + "/menu_photo.jpg", size: 100, mtime: 1, kind: .photo),
            MediaFile(path: goa + "/sunset_ride.mp4", size: 200, mtime: 2, kind: .video),
            MediaFile(path: goa + "/old_cliff.jpg", size: 300, mtime: 3, kind: .photo),
            MediaFile(path: goa + "/hidden_clip.mp4", size: 400, mtime: 4, kind: .video),
            MediaFile(path: goa + "/offline_menu.jpg", size: 500, mtime: 5, kind: .photo),
        ]
        try store.upsertMedia([
            MediaRecord(
                file: files[0],
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 15.29, longitude: 74.12),
                    gpsSource: .metadata,
                    captured: LocalDateTime(year: 2025, month: 5, day: 2, hour: 12, minute: 0)
                )
            ),
            MediaRecord(
                file: files[1],
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 15.30, longitude: 74.13),
                    gpsSource: .metadata,
                    captured: LocalDateTime(year: 2025, month: 5, day: 3, hour: 18, minute: 0),
                    durationSec: 120.0
                )
            ),
            MediaRecord(
                file: files[2],
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 15.31, longitude: 74.14),
                    gpsSource: .metadata,
                    captured: LocalDateTime(year: 2023, month: 11, day: 14, hour: 17, minute: 30)
                )
            ),
            MediaRecord(
                file: files[3],
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 15.32, longitude: 74.15),
                    gpsSource: .metadata,
                    captured: LocalDateTime(year: 2025, month: 5, day: 4, hour: 18, minute: 0),
                    durationSec: 45.0
                )
            ),
            MediaRecord(
                file: files[4],
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 15.33, longitude: 74.16),
                    gpsSource: .metadata,
                    captured: LocalDateTime(year: 2025, month: 5, day: 5, hour: 9, minute: 0)
                )
            ),
        ], folderPath: goa)

        let rows = try store.fetchMediaPage(filter: MediaGridFilter(includeHidden: true), sort: .oldestFirst, limit: 20, offset: 0)
        let idByPath = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0.id) })
        let menuID = try #require(idByPath[goa + "/menu_photo.jpg"])
        let videoID = try #require(idByPath[goa + "/sunset_ride.mp4"])
        let oldCliffID = try #require(idByPath[goa + "/old_cliff.jpg"])
        let hiddenID = try #require(idByPath[goa + "/hidden_clip.mp4"])
        let offlineID = try #require(idByPath[goa + "/offline_menu.jpg"])

        try store.setAspects([
            (id: menuID, aspect: 1.75),
            (id: videoID, aspect: 0.75),
        ])
        try store.setHidden(mediaID: hiddenID, isHidden: true)
        try store.setOCRText(mediaID: menuID, text: "PALOLEM BEACH SHACK MENU")
        try store.setOCRText(mediaID: offlineID, text: "PALOLEM BEACH SHACK MENU")
        try store.setStoryText(mediaID: videoID, text: "Motorbike ride along sunset cliff")
        try store.saveAutoTags(mediaID: videoID, groupKind: .sound, labels: ["ocean_waves", "wind"])
        try store.setStoryText(mediaID: hiddenID, text: "Hidden sunset cliff")

        // Build synthetic 4-dim frame embeddings: video has 2 matching moments at 14s and 84s.
        let packed = [
            makeNormalizedEmbedding([1, 0, 0, 0]),       // menuID (orthogonal to [0, 1, 0, 0])
            makeNormalizedEmbedding([0, 0.92, 0.08, 0]), // videoID @ 14s
            makeNormalizedEmbedding([0, 1, 0, 0]),       // videoID @ 84s
            makeNormalizedEmbedding([0, 0.85, 0.15, 0]), // oldCliffID (visual-only match)
            makeNormalizedEmbedding([0, 1, 0, 0]),       // hiddenID (excluded when includeHidden=false)
        ].reduce(into: Data()) { $0.append(EmbeddingCodec.encode($1)) }

        let embeddings = FrameEmbeddings(
            dimension: 4,
            frameIDs: [1, 2, 3, 4, 5],
            mediaIDs: [menuID, videoID, videoID, oldCliffID, hiddenID],
            times: [nil, 14.0, 84.0, nil, nil],
            people: [0, 0, 0, 0, 0],
            packed: packed
        )
        let frameSearch = FrameSearch(embeddings: embeddings)

        let model = AppModel()
        model.settings.visualSearchEnabled = false
        model.settings.geocodingEnabled = false
        model.settings.autoPlaceCovers = false
        model.load(databaseURL: dbURL)

        // Blank query returns empty.
        let blank = await model.searchHybrid(query: "   ", filter: model.makeMediaGridFilter())
        #expect(blank.rows.isEmpty)

        // FTS5-only mode matches OCR + sound tags; offlineID matches too but its file is missing.
        let ocrResult = await model.searchHybrid(
            query: "PALOLEM",
            filter: model.makeMediaGridFilter(kind: .photos)
        )
        #expect(ocrResult.rows.map(\.id) == [menuID])
        #expect(ocrResult.rows.first?.aspect == 1.75)
        #expect(ocrResult.matchedMomentsByID.isEmpty)

        let soundResult = await model.searchHybrid(
            query: "ocean_waves",
            filter: model.makeMediaGridFilter()
        )
        #expect(soundResult.rows.map(\.id) == [videoID])

        // Hybrid mode ranks .hybrid (videoID) above .visual (oldCliffID), excludes hiddenID,
        // and propagates video matchedMoments [14.0, 84.0].
        let hybridBest = await model.searchHybrid(
            query: "cliff",
            filter: model.makeMediaGridFilter(),
            sort: .bestMatch,
            frameSearchOverride: frameSearch,
            queryEmbedderOverride: { _ in makeNormalizedEmbedding([0, 1, 0, 0]) }
        )
        #expect(hybridBest.rows.map(\.id) == [videoID, oldCliffID])
        #expect(hybridBest.matchReasonByID[videoID] == .hybrid)
        #expect(hybridBest.matchReasonByID[oldCliffID] == .visual)
        #expect(hybridBest.rows.first?.aspect == 0.75)
        #expect(hybridBest.matchedMomentsByID[videoID] == [14.0, 84.0])
        #expect(hybridBest.yearOffsets.isEmpty)

        // Chronological sort oldestFirst flips order and builds contiguous YearOffsets.
        let hybridOldest = await model.searchHybrid(
            query: "cliff",
            filter: model.makeMediaGridFilter(),
            sort: .oldestFirst,
            frameSearchOverride: frameSearch,
            queryEmbedderOverride: { _ in makeNormalizedEmbedding([0, 1, 0, 0]) }
        )
        #expect(hybridOldest.rows.map(\.id) == [oldCliffID, videoID])
        #expect(hybridOldest.yearOffsets == [
            YearOffset(year: 2023, firstIndex: 0, count: 1),
            YearOffset(year: 2025, firstIndex: 1, count: 1),
        ])
        #expect(hybridOldest.matchedMomentsByID[videoID] == [14.0, 84.0])

        // Year filter restricts both FTS and FrameSearch hits.
        model.filter = PlaceFilter(years: [2025])
        let yearFiltered = await model.searchHybrid(
            query: "cliff",
            filter: model.makeMediaGridFilter(),
            sort: .bestMatch,
            frameSearchOverride: frameSearch,
            queryEmbedderOverride: { _ in makeNormalizedEmbedding([0, 1, 0, 0]) }
        )
        #expect(yearFiltered.rows.map(\.id) == [videoID])
    }

    @Test @MainActor func cameraOffsetsUpdateTimestampsAndRerunGPSInference() async throws {
        let dbURL = makeHybridTestDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        let store = try LibraryStore(url: dbURL)
        try store.addFolder(path: "/trips/spiti")
        try store.upsertMedia([
            MediaRecord(
                file: MediaFile(path: "/trips/spiti/sony_gps.jpg", size: 100, mtime: 1, kind: .photo),
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 32.24, longitude: 78.03),
                    gpsSource: .metadata,
                    captured: LocalDateTime(year: 2025, month: 6, day: 1, hour: 8, minute: 0, second: 0),
                    utcOffsetMinutes: 330,
                    dateSource: .exifOriginal,
                    cameraModel: "Sony A7IV"
                )
            ),
            MediaRecord(
                file: MediaFile(path: "/trips/spiti/iphone_no_gps.jpg", size: 200, mtime: 2, kind: .photo),
                metadata: ExtractedMetadata(
                    coordinate: nil,
                    gpsSource: nil,
                    captured: LocalDateTime(year: 2025, month: 6, day: 1, hour: 10, minute: 15, second: 0),
                    utcOffsetMinutes: 330,
                    dateSource: .exifOriginal,
                    cameraModel: "Apple iPhone 15 Pro"
                )
            ),
        ], folderPath: "/trips/spiti")

        let model = AppModel()
        model.settings.visualSearchEnabled = false
        model.settings.geocodingEnabled = false
        model.settings.autoPlaceCovers = false
        model.load(databaseURL: dbURL)

        let initialCameras = await model.loadCameraOffsets()
        #expect(initialCameras.count == 2)
        #expect(initialCameras.first { $0.cameraModel == "Sony A7IV" }?.offsetSeconds == 0)
        #expect(initialCameras.first { $0.cameraModel == "Sony A7IV" }?.mediaCount == 1)

        // Initially 2h15m apart -> outside 30m window -> iphone has no inferred GPS.
        let firstBuild = await model.rerunGPSInference()
        #expect(firstBuild?.placeCount == 1)
        let rowsBefore = try store.fetchMediaPage(filter: MediaGridFilter(), sort: .oldestFirst, limit: 10, offset: 0)
        let sonyID = try #require(rowsBefore.first { $0.path.hasSuffix("sony_gps.jpg") }?.id)
        let iphoneID = try #require(rowsBefore.first { $0.path.hasSuffix("iphone_no_gps.jpg") }?.id)
        #expect(try store.fetchMediaDetail(mediaID: iphoneID)?.gpsSource == nil)

        // Shift Sony camera clock forward +2h (+7200s) -> 10:00:00 (within 15m of 10:15:00).
        let updated = await model.updateCameraOffset(cameraModel: "Sony A7IV", offsetSeconds: 7200)
        #expect(updated == true)
        #expect(try store.fetchCameraOffsets() == ["Sony A7IV": 7200])

        let updatedCameras = await model.loadCameraOffsets()
        #expect(updatedCameras.first { $0.cameraModel == "Sony A7IV" }?.offsetSeconds == 7200)
        #expect(try store.fetchMediaDetail(mediaID: sonyID)?.capturedLocal == "2025-06-01T10:00:00")

        // Re-running GPS inference now infers location for iphone_no_gps.jpg from Sony anchor!
        let rebuilt = await model.rerunGPSInference()
        #expect(rebuilt?.placeCount == 1)

        let iphoneDetail = try #require(await model.loadMediaDetail(mediaID: iphoneID))
        #expect(iphoneDetail.gpsSource == .inferred)
        #expect(iphoneDetail.inferredAnchorID == sonyID)
        #expect(iphoneDetail.inferredDeltaSec == 900)
        #expect(iphoneDetail.effectiveCoordinate == Coordinate(latitude: 32.24, longitude: 78.03))

        // Verify pipeline stage stats and model storage inspection run cleanly.
        let stageStats = await model.loadV2PipelineStageStats()
        #expect(stageStats.totalMedia == 2)
        #expect(stageStats.totalVideos == 0)

        let storageReport = await model.inspectV2ModelStorage()
        #expect(storageReport.vlmEntry.title.contains("Qwen3-VL-4B-Instruct-4bit"))
        #expect(storageReport.whisperEntry.title.contains("WhisperKit"))
    }
}
