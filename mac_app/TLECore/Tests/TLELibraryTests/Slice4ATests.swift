import Foundation
import Testing
import TLEExtraction
import TLEModels
import TLEStore
import TLEVision
@testable import TLELibrary

@Suite struct Slice4ATests {
    private func tempDBURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("tle-slice4a-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("library.sqlite")
    }

    private func makeRecord(
        _ path: String,
        kind: MediaKind = .photo,
        lat: Double? = nil,
        lon: Double? = nil,
        gps: GPSSource? = .metadata,
        captured: LocalDateTime? = nil,
        offsetMin: Int? = 330,
        cameraModel: String? = nil,
        durationSec: Double? = nil
    ) -> MediaRecord {
        let coord = lat.flatMap { la in lon.map { Coordinate(latitude: la, longitude: $0) } }
        return MediaRecord(
            file: MediaFile(path: path, size: 100, mtime: 1000, kind: kind),
            metadata: ExtractedMetadata(
                coordinate: coord,
                gpsSource: coord == nil ? nil : gps,
                captured: captured,
                utcOffsetMinutes: offsetMin,
                dateSource: captured == nil ? nil : .exifOriginal,
                cameraModel: cameraModel,
                durationSec: durationSec
            )
        )
    }

    @Test func cameraOffsetsAndReinferenceWithAnchorTrackingAndOverrides() throws {
        let store = try LibraryStore(url: tempDBURL())
        try store.addFolder(path: "/lib/spiti")
        let service = LibraryService(store: store)

        let recs = [
            // Sony camera clock is 2 hours behind (recorded 08:00 instead of 10:00).
            makeRecord("/lib/spiti/sony_anchor.jpg", lat: 32.24, lon: 78.03,
                       captured: LocalDateTime(year: 2025, month: 6, day: 1, hour: 8, minute: 0, second: 0),
                       cameraModel: "Sony A7IV"),
            // iPhone took a non-GPS shot at 10:15 (too far from 08:00, within 30 min of 10:00).
            makeRecord("/lib/spiti/iphone_inferred.jpg",
                       captured: LocalDateTime(year: 2025, month: 6, day: 1, hour: 10, minute: 15, second: 0),
                       cameraModel: "Apple iPhone 15 Pro"),
            // Video with duration & manual override (must survive rebuildPlaces).
            makeRecord("/lib/spiti/moved_clip.mp4", kind: .video,
                       captured: LocalDateTime(year: 2025, month: 6, day: 1, hour: 10, minute: 20, second: 0),
                       cameraModel: "DJI Osmo Action 4", durationSec: 18.5),
            // Cleared GPS file (must NOT get re-inferred or placed).
            makeRecord("/lib/spiti/cleared.jpg", lat: 32.25, lon: 78.04,
                       captured: LocalDateTime(year: 2025, month: 6, day: 1, hour: 10, minute: 25, second: 0)),
        ]
        try store.upsertMedia(recs, folderPath: "/lib/spiti")

        let rows = try store.fetchMediaPage(filter: MediaGridFilter(includeHidden: true), limit: 50, offset: 0)
        let idByPath = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0.id) })
        let anchorID = idByPath["/lib/spiti/sony_anchor.jpg"]!
        let inferredID = idByPath["/lib/spiti/iphone_inferred.jpg"]!
        let movedID = idByPath["/lib/spiti/moved_clip.mp4"]!
        let clearedID = idByPath["/lib/spiti/cleared.jpg"]!

        // Apply manual move + clear overrides.
        try store.setManualLocation(mediaID: movedID, lat: 32.30, lon: 78.10)
        try store.clearLocation(mediaID: clearedID)

        // Initially with 0 offset, iphone_inferred is 2h15m away from sony_anchor -> not inferred.
        _ = try service.rebuildPlaces(settings: ScanSettings())
        #expect(try store.fetchMediaDetail(mediaID: inferredID)?.gpsSource == nil)

        // Apply +7200s (+2h) camera offset to Sony A7IV; verify timestamp shifts + CRUD works.
        try store.setCameraOffset(cameraModel: "Sony A7IV", offsetSeconds: 7200)
        #expect(try store.fetchCameraOffsets() == ["Sony A7IV": 7200])
        let shiftedSony = try #require(try store.fetchMediaDetail(mediaID: anchorID))
        #expect(shiftedSony.capturedLocal == "2025-06-01T10:00:00")
        #expect(shiftedSony.capturedAt == "2025-06-01T10:00:00+05:30")

        // Updating offset applies only the delta (+600s -> 10:10:00).
        try store.setCameraOffset(cameraModel: "Sony A7IV", offsetSeconds: 7800)
        #expect(try store.fetchMediaDetail(mediaID: anchorID)?.capturedLocal == "2025-06-01T10:10:00")

        // Rebuilding places now infers iphone_inferred from sony_anchor (+300s = 10:15 - 10:10)
        // while preserving moved_clip and cleared overrides!
        _ = try service.rebuildPlaces(settings: ScanSettings())

        let inferredDetail = try #require(try store.fetchMediaDetail(mediaID: inferredID))
        #expect(inferredDetail.gpsSource == .inferred)
        #expect(inferredDetail.inferredAnchorID == anchorID)
        #expect(inferredDetail.inferredAnchorPath == "/lib/spiti/sony_anchor.jpg")
        #expect(inferredDetail.inferredAnchorCapturedLocal == "2025-06-01T10:10:00")
        #expect(inferredDetail.inferredDeltaSec == 300)

        let movedDetail = try #require(try store.fetchMediaDetail(mediaID: movedID))
        #expect(movedDetail.locationOverridden == true)
        #expect(movedDetail.manualLat == 32.30)
        #expect(movedDetail.manualLon == 78.10)
        #expect(movedDetail.durationSec == 18.5)
        #expect(movedDetail.cameraModel == "DJI Osmo Action 4")
        #expect(movedDetail.placeID != nil)

        let clearedDetail = try #require(try store.fetchMediaDetail(mediaID: clearedID))
        #expect(clearedDetail.locationOverridden == true)
        #expect(clearedDetail.manualLat == nil)
        #expect(clearedDetail.placeID == nil)
        #expect(clearedDetail.effectiveCoordinate == nil)
    }

    @Test func ocrAndSoundTagsPersistAndSyncFTS5AndHybridSearch() throws {
        let store = try LibraryStore(url: tempDBURL())
        try store.addFolder(path: "/lib/goa")

        let recs = [
            makeRecord("/lib/goa/cafe.jpg", kind: .photo, lat: 15.30, lon: 73.90,
                       captured: LocalDateTime(year: 2025, month: 5, day: 1, hour: 17, minute: 0, second: 0)),
            makeRecord("/lib/goa/ocean.mp4", kind: .video, lat: 15.31, lon: 73.91,
                       captured: LocalDateTime(year: 2025, month: 5, day: 2, hour: 18, minute: 0, second: 0),
                       durationSec: 25.0),
            makeRecord("/lib/goa/hidden.jpg", kind: .photo, lat: 15.32, lon: 73.92,
                       captured: LocalDateTime(year: 2025, month: 5, day: 3, hour: 19, minute: 0, second: 0)),
            makeRecord("/lib/goa/old_trip.jpg", kind: .photo, lat: 15.33, lon: 73.93,
                       captured: LocalDateTime(year: 2024, month: 5, day: 3, hour: 19, minute: 0, second: 0)),
        ]
        try store.upsertMedia(recs, folderPath: "/lib/goa")

        let rows = try store.fetchMediaPage(filter: MediaGridFilter(includeHidden: true), limit: 50, offset: 0)
        let ids = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0.id) })
        let cafeID = ids["/lib/goa/cafe.jpg"]!
        let oceanID = ids["/lib/goa/ocean.mp4"]!
        let hiddenID = ids["/lib/goa/hidden.jpg"]!
        let oldID = ids["/lib/goa/old_trip.jpg"]!

        try store.setHidden(mediaID: hiddenID, isHidden: true)
        try store.setOCRText(mediaID: cafeID, text: "SUNSET SHACK MENU")
        try store.setStoryText(mediaID: oceanID, text: "Riding beside the sunset waves")
        try store.saveAutoTags(mediaID: oceanID, groupKind: .sound, labels: ["ocean_waves", "wind", "laughter"])
        try store.setStoryText(mediaID: hiddenID, text: "sunset secret")
        try store.setStoryText(mediaID: oldID, text: "sunset 2024")
        try store.rebuildMediaFTS(mediaID: cafeID)

        // Verify sound tags + hiding one survives re-running saveAutoTags.
        try store.removeOrHideTag(mediaID: oceanID, groupKind: .sound, label: "wind")
        try store.saveAutoTags(mediaID: oceanID, groupKind: .sound, labels: ["ocean_waves", "wind", "music"])
        let oceanDetail = try #require(try store.fetchMediaDetail(mediaID: oceanID))
        let soundLabels = Set(oceanDetail.tags.filter { $0.groupKind == .sound }.map(\.label))
        #expect(soundLabels == ["ocean_waves", "music"])
        #expect(!soundLabels.contains("wind"))

        // FTS5-only HybridSearchEngine searches OCR and sound tags and respects filters.
        let ftsOnly = try HybridSearchEngine(store: store, model: nil)
        #expect(try ftsOnly.search("SHACK").map(\.mediaID) == [cafeID])
        #expect(try ftsOnly.search("music").map(\.mediaID) == [oceanID])
        #expect(try ftsOnly.search("wind").isEmpty)

        // Hybrid mode with synthetic FrameSearch embeddings (4-dim normalized vectors).
        func unit(_ v: [Float]) -> [Float] { EmbeddingCodec.normalized(v) }
        let packed = [
            unit([1, 0, 0, 0]),       // cafeID (visual score = 0.0 for sunset vector [0, 1, 0, 0])
            unit([0, 0.9, 0.1, 0]),   // oceanID frame @ 4s (visual + text -> .hybrid!)
            unit([0, 1, 0, 0]),       // oceanID frame @ 12s
            unit([0, 1, 0, 0]),       // hiddenID (must be excluded when includeHidden == false)
            unit([0, 1, 0, 0]),       // oldID (visual-only for "waves" query)
        ].reduce(into: Data()) { $0.append(EmbeddingCodec.encode($1)) }

        let embeddings = FrameEmbeddings(
            dimension: 4,
            frameIDs: [1, 2, 3, 4, 5],
            mediaIDs: [cafeID, oceanID, oceanID, hiddenID, oldID],
            times: [nil, 4.0, 12.0, nil, nil],
            people: [0, 0, 0, 0, 0],
            packed: packed
        )
        let hybrid = HybridSearchEngine(
            store: store,
            frameSearch: FrameSearch(embeddings: embeddings),
            queryEmbedder: { _ in EmbeddingCodec.normalized([0, 1, 0, 0]) }
        )

        // Query "sunset": matches oceanID (text + visual -> .hybrid with moments), oldID (text + visual -> .hybrid),
        // and excludes hiddenID unless includeHidden is true.
        let hits = try hybrid.search("sunset")
        #expect(hits.map(\.mediaID).contains(oceanID))
        #expect(!hits.map(\.mediaID).contains(hiddenID))
        let oceanHit = try #require(hits.first { $0.mediaID == oceanID })
        #expect(oceanHit.matchReason == .hybrid)
        #expect(oceanHit.matchedMoments == [4.0, 12.0])

        // Query "waves": oceanID matches both FTS ("waves") and visual (.hybrid), oldID matches only visual (.visual).
        let waveHits = try hybrid.search("waves")
        #expect(waveHits.first?.mediaID == oceanID)
        #expect(waveHits.first?.matchReason == .hybrid)
        let oldWaveHit = try #require(waveHits.first { $0.mediaID == oldID })
        #expect(oldWaveHit.matchReason == .visual)
        #expect((waveHits.first?.score ?? 0) > oldWaveHit.score)

        // Year filter restricts both FTS5 and FrameSearch results.
        let hits2025 = try hybrid.search("waves", filter: MediaGridFilter(years: [2025]))
        #expect(hits2025.map(\.mediaID) == [oceanID])
    }
}
