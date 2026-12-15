import Foundation
import Testing
import TLEModels
import TLEStore
import TLEVision
@testable import TLELibrary

private func tempDBURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tle-cover-test-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("library.sqlite")
}

private func media(_ path: String, kind: MediaKind = .photo, lat: Double = 14.0, lon: Double = 74.0,
                   gpsSource: GPSSource? = .metadata, day: Int = 1, hour: Int = 10) -> MediaRecord {
    MediaRecord(
        file: MediaFile(path: path, size: 100, mtime: 1_700_000_000, kind: kind),
        metadata: ExtractedMetadata(
            coordinate: Coordinate(latitude: lat, longitude: lon),
            gpsSource: gpsSource,
            captured: LocalDateTime(year: 2026, month: 3, day: day, hour: hour, minute: 0, second: 0),
            utcOffsetMinutes: 330,
            dateSource: .exifOriginal))
}

@Suite struct PlaceCoverPickerTests {
    @Test func heuristicPrefersPhotosNonRawAndMiddleShot() {
        let candidates = [
            CoverCandidate(mediaID: 1, placeID: 1, path: "/p/01_clip.mp4", kind: .video, gpsSource: .metadata),
            CoverCandidate(mediaID: 2, placeID: 1, path: "/p/02_raw.dng", kind: .photo, gpsSource: .metadata),
            CoverCandidate(mediaID: 3, placeID: 1, path: "/p/03_first.jpg", kind: .photo, gpsSource: .metadata),
            CoverCandidate(mediaID: 4, placeID: 1, path: "/p/04_mid.heic", kind: .photo, gpsSource: .metadata),
            CoverCandidate(mediaID: 5, placeID: 1, path: "/p/05_last.jpg", kind: .photo, gpsSource: .metadata),
        ]
        let pick = PlaceCoverPicker.pickCover(from: candidates, isAvailable: { _ in true })
        #expect(pick == PlaceCoverPick(path: "/p/04_mid.heic", isVisual: false))

        let onlyVideos = [
            CoverCandidate(mediaID: 1, placeID: 1, path: "/p/v1.mp4", kind: .video),
            CoverCandidate(mediaID: 2, placeID: 1, path: "/p/v2.mp4", kind: .video),
            CoverCandidate(mediaID: 3, placeID: 1, path: "/p/v3.mp4", kind: .video),
        ]
        let videoPick = PlaceCoverPicker.pickCover(from: onlyVideos, isAvailable: { _ in true })
        #expect(videoPick == PlaceCoverPick(path: "/p/v2.mp4", isVisual: false))

        let offline = PlaceCoverPicker.pickCover(from: candidates, isAvailable: { $0 == "/p/02_raw.dng" })
        #expect(offline == PlaceCoverPick(path: "/p/02_raw.dng", isVisual: false))

        #expect(PlaceCoverPicker.pickCover(from: candidates, isAvailable: { _ in false }) == nil)
    }

    @Test func visualScoringPenalizesJunkAndPicksScenicPromptMatch() {
        let pos = EmbeddingCodec.normalized([1, 0, 0, 0])
        let neg = EmbeddingCodec.normalized([0, 1, 0, 0])
        let prompts = PlaceCoverPicker.Prompts(positive: pos, negative: neg)

        let docVec = EmbeddingCodec.encode(EmbeddingCodec.normalized([0.1, 0.99, 0, 0]))
        let scenicVec = EmbeddingCodec.encode(EmbeddingCodec.normalized([0.95, 0.05, 0.2, 0]))
        let outlierVec = EmbeddingCodec.encode(EmbeddingCodec.normalized([0.5, 0.1, 0.8, 0]))

        let candidates = [
            CoverCandidate(
                mediaID: 1, placeID: 1, path: "/p/receipt.jpg", kind: .photo, gpsSource: .metadata,
                frameID: 10, people: 0, embeddingData: docVec,
                tags: [SceneTag(label: "document", confidence: 0.9)]),
            CoverCandidate(
                mediaID: 2, placeID: 1, path: "/p/outlier.jpg", kind: .photo, gpsSource: .metadata,
                frameID: 11, people: 0, embeddingData: outlierVec,
                tags: []),
            CoverCandidate(
                mediaID: 3, placeID: 1, path: "/p/viewpoint.jpg", kind: .photo, gpsSource: .metadata,
                frameID: 12, people: 1, embeddingData: scenicVec,
                tags: [SceneTag(label: "landscape", confidence: 0.85)]),
        ]

        let pick = PlaceCoverPicker.pickCover(from: candidates, prompts: prompts, isAvailable: { _ in true })
        #expect(pick == PlaceCoverPick(path: "/p/viewpoint.jpg", isVisual: true))
    }

    @Test func storeIntegrationPicksVisualAndHeuristicPlaces() throws {
        let dbURL = tempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let store = try LibraryStore(url: dbURL)
        try store.addFolder(path: "/trip")
        try store.upsertMedia([
            media("/trip/a1.jpg", lat: 14.1, lon: 74.1, hour: 9),
            media("/trip/a2.jpg", lat: 14.1, lon: 74.1, hour: 10),
            media("/trip/b1.jpg", lat: 25.7, lon: 84.8, hour: 11),
            media("/trip/b2.jpg", lat: 25.7, lon: 84.8, hour: 12),
            media("/trip/b3.jpg", lat: 25.7, lon: 84.8, hour: 13),
        ], folderPath: "/trip")
        try store.replacePlaces([
            PlaceRecord(clusterID: "c1", month: "2026-03", center: Coordinate(latitude: 14.1, longitude: 74.1),
                        mediaPaths: ["/trip/a1.jpg", "/trip/a2.jpg"], firstCaptured: nil, lastCaptured: nil),
            PlaceRecord(clusterID: "c2", month: "2026-03", center: Coordinate(latitude: 25.7, longitude: 84.8),
                        mediaPaths: ["/trip/b1.jpg", "/trip/b2.jpg", "/trip/b3.jpg"], firstCaptured: nil, lastCaptured: nil),
        ])

        let places = try store.makeQueries().allPlaces()
        let p1 = try #require(places.first { $0.clusterID == "c1" })
        let p2 = try #require(places.first { $0.clusterID == "c2" })

        let allCandidates = try store.visualIndexCandidates(model: "mobileclip-s0")
        let a1 = try #require(allCandidates.first { $0.file.path == "/trip/a1.jpg" })
        let a2 = try #require(allCandidates.first { $0.file.path == "/trip/a2.jpg" })
        let badVec = EmbeddingCodec.encode(EmbeddingCodec.normalized([0, 1, 0, 0]))
        let goodVec = EmbeddingCodec.encode(EmbeddingCodec.normalized([1, 0, 0, 0]))
        try store.saveVisualIndexBatch([
            (a1, [IndexedFrame(timeSec: nil, people: 0, embedding: badVec, tags: [SceneTag(label: "screenshot", confidence: 0.9)])], nil),
            (a2, [IndexedFrame(timeSec: nil, people: 1, embedding: goodVec, tags: [SceneTag(label: "mountain", confidence: 0.8)])], nil),
        ], model: "mobileclip-s0")

        let prompts = PlaceCoverPicker.Prompts(
            positive: EmbeddingCodec.normalized([1, 0, 0, 0]),
            negative: EmbeddingCodec.normalized([0, 1, 0, 0])
        )
        let picks = try PlaceCoverPicker.pickCovers(
            for: [p1.id, p2.id],
            store: store,
            modelID: "mobileclip-s0",
            prompts: prompts,
            isAvailable: { _ in true }
        )
        #expect(picks[p1.id] == PlaceCoverPick(path: "/trip/a2.jpg", isVisual: true))
        #expect(picks[p2.id] == PlaceCoverPick(path: "/trip/b2.jpg", isVisual: false))
    }
}
