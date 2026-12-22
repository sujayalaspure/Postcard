import Foundation
import os
import Testing
import TLEModels
import TLEStore
import TLEVision
@testable import AppCore

private func makeDetailTestDBURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tle-app-detail-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("library.sqlite")
}

private func makeUnitEmbedding(dominantIndex: Int, secondaryIndex: Int? = nil, secondaryWeight: Float = 0) -> [Float] {
    var vec = [Float](repeating: 0, count: 512)
    vec[dominantIndex] = 1.0
    if let secondaryIndex {
        vec[secondaryIndex] = secondaryWeight
    }
    return EmbeddingCodec.normalized(vec)
}

@Suite struct PostcardDetailUITests {
    @Test @MainActor func detailQueriesFolderNeighborsVisualSimilarityAndSameDay() async throws {
        let dbURL = makeDetailTestDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        let store = try LibraryStore(url: dbURL)
        try store.addFolder(path: "/trips")
        let files = [
            MediaRecord(
                file: MediaFile(path: "/trips/goa/a_anchor.jpg", size: 100, mtime: 1, kind: .photo),
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 15.29, longitude: 74.12),
                    gpsSource: .metadata,
                    captured: LocalDateTime(year: 2025, month: 5, day: 3, hour: 10, minute: 0)
                )
            ),
            MediaRecord(
                file: MediaFile(path: "/trips/goa/b_same_day.mov", size: 200, mtime: 2, kind: .video),
                metadata: ExtractedMetadata(
                    coordinate: nil,
                    gpsSource: nil,
                    captured: LocalDateTime(year: 2025, month: 5, day: 3, hour: 17, minute: 30)
                )
            ),
            MediaRecord(
                file: MediaFile(path: "/trips/hampi/c_other_day.jpg", size: 300, mtime: 3, kind: .photo),
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 15.33, longitude: 76.46),
                    gpsSource: .metadata,
                    captured: LocalDateTime(year: 2025, month: 5, day: 6, hour: 8, minute: 15)
                )
            ),
            MediaRecord(
                file: MediaFile(path: "/trips/hampi/d_unrelated.jpg", size: 400, mtime: 4, kind: .photo),
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 15.34, longitude: 76.47),
                    gpsSource: .metadata,
                    captured: LocalDateTime(year: 2025, month: 5, day: 7, hour: 9, minute: 0)
                )
            ),
        ]
        try store.upsertMedia(files, folderPath: "/trips")

        let allRows = try store.fetchMediaPage(filter: MediaGridFilter(), sort: .oldestFirst, limit: 10, offset: 0)
        #expect(allRows.count == 4)
        let anchorID = allRows[0].id
        let sameDayID = allRows[1].id
        let otherDayID = allRows[2].id
        let unrelatedID = allRows[3].id

        let modelID = "mobileclip-s0"
        try store.saveVisualIndexBatch([
            (
                candidate: VisualIndexCandidate(mediaID: anchorID, file: files[0].file),
                frames: [IndexedFrame(
                    timeSec: nil,
                    people: 1,
                    embedding: EmbeddingCodec.encode(makeUnitEmbedding(dominantIndex: 0)),
                    tags: [SceneTag(label: "beach", confidence: 0.92)]
                )],
                error: nil
            ),
            (
                candidate: VisualIndexCandidate(mediaID: sameDayID, file: files[1].file),
                frames: [IndexedFrame(
                    timeSec: 4.0,
                    people: 0,
                    embedding: EmbeddingCodec.encode(makeUnitEmbedding(dominantIndex: 0, secondaryIndex: 1, secondaryWeight: 0.2)),
                    tags: [SceneTag(label: "sunset", confidence: 0.85)]
                )],
                error: nil
            ),
            (
                candidate: VisualIndexCandidate(mediaID: otherDayID, file: files[2].file),
                frames: [IndexedFrame(
                    timeSec: nil,
                    people: 0,
                    embedding: EmbeddingCodec.encode(makeUnitEmbedding(dominantIndex: 0, secondaryIndex: 2, secondaryWeight: 0.5)),
                    tags: []
                )],
                error: nil
            ),
            (
                candidate: VisualIndexCandidate(mediaID: unrelatedID, file: files[3].file),
                frames: [IndexedFrame(
                    timeSec: nil,
                    people: 0,
                    embedding: EmbeddingCodec.encode(makeUnitEmbedding(dominantIndex: 10)),
                    tags: []
                )],
                error: nil
            ),
        ], model: modelID)

        let model = AppModel()
        model.settings.visualSearchEnabled = false
        model.settings.geocodingEnabled = false
        model.settings.autoPlaceCovers = false
        model.load(databaseURL: dbURL)

        let detail = await model.loadMediaDetail(mediaID: anchorID)
        #expect(detail?.id == anchorID)
        #expect(detail?.tags.contains(where: { $0.groupKind == .picture && $0.label == "beach" }) == true)

        let listRows = await model.loadMediaRows(ids: [otherDayID, anchorID, sameDayID])
        #expect(listRows.map(\.id) == [otherDayID, anchorID, sameDayID])

        let folderNeighbors = await model.loadFolderNeighbors(mediaID: anchorID, limit: 10)
        #expect(folderNeighbors.map(\.id) == [sameDayID])

        let frameSearch = FrameSearch(embeddings: try store.frameEmbeddings(model: modelID, dimension: 512))
        let similar = await model.loadVisuallySimilar(
            mediaID: anchorID,
            capturedLocal: detail?.capturedLocal,
            limit: 10,
            frameSearchOverride: frameSearch
        )
        #expect(similar.map(\.id) == [sameDayID, otherDayID])
        #expect(similar[0].isSameDay == true)
        #expect(similar[1].isSameDay == false)
    }

    @Test @MainActor func sqliteOnlyMutationsPersistAndPostNotification() async throws {
        let dbURL = makeDetailTestDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        let store = try LibraryStore(url: dbURL)
        try store.addFolder(path: "/trips")
        let file = MediaFile(path: "/trips/nonexistent_drive/IMG_001.jpg", size: 512, mtime: 10, kind: .photo)
        try store.upsertMedia([
            MediaRecord(
                file: file,
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 12.97, longitude: 77.59),
                    gpsSource: .inferred,
                    captured: LocalDateTime(year: 2025, month: 6, day: 1, hour: 12, minute: 0)
                )
            )
        ], folderPath: "/trips")

        let row = try store.fetchMediaPage(filter: MediaGridFilter(), sort: .newestFirst, limit: 1, offset: 0)[0]
        try store.saveVisualIndexBatch([
            (
                candidate: VisualIndexCandidate(mediaID: row.id, file: file),
                frames: [IndexedFrame(
                    timeSec: nil,
                    people: 0,
                    embedding: EmbeddingCodec.encode(makeUnitEmbedding(dominantIndex: 3)),
                    tags: [SceneTag(label: "mountain_road", confidence: 0.91)]
                )],
                error: nil
            )
        ], model: "mobileclip-s0")

        let model = AppModel()
        model.settings.visualSearchEnabled = false
        model.settings.geocodingEnabled = false
        model.settings.autoPlaceCovers = false
        model.load(databaseURL: dbURL)

        let mutationNotifications = OSAllocatedUnfairLock(initialState: 0)
        let token = NotificationCenter.default.addObserver(
            forName: .postcardLibraryDidMutate,
            object: nil,
            queue: nil
        ) { _ in
            mutationNotifications.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        // Favorite & Hidden
        let favUpdated = await model.setMediaFavorite(mediaID: row.id, isFavorite: true)
        #expect(favUpdated?.isFavorite == true)

        let hiddenUpdated = await model.setMediaHidden(mediaID: row.id, isHidden: true)
        #expect(hiddenUpdated?.isHidden == true)

        // Manual location override & Clear
        let moved = await model.setMediaManualLocation(mediaID: row.id, lat: 15.1234, lon: 74.5678)
        #expect(moved?.locationOverridden == true)
        #expect(moved?.effectiveCoordinate == Coordinate(latitude: 15.1234, longitude: 74.5678))
        model.selectedTripID = "some-trip"
        #expect(model.showOnMap(detail: moved!) == true)
        #expect(model.selectedTripID == nil)
        #expect(model.mapFocusMediaID == row.id)
        #expect(model.mapZoomRequest == [Coordinate(latitude: 15.1234, longitude: 74.5678)])

        let cleared = await model.clearMediaLocation(mediaID: row.id)
        #expect(cleared?.locationOverridden == true)
        #expect(cleared?.effectiveCoordinate == nil)

        // Story edit
        let storied = await model.setMediaStoryText(mediaID: row.id, text: "Sunset ride up the ghats")
        #expect(storied?.storyText == "Sunset ride up the ghats")
        #expect(storied?.storyEdited == true)

        // Keywords & auto-tag removal
        let tagged = await model.addMediaKeyword(mediaID: row.id, label: "monsoon")
        #expect(tagged?.tags.contains(where: { $0.groupKind == .keyword && $0.label == "monsoon" }) == true)
        #expect(tagged?.tags.contains(where: { $0.groupKind == .picture && $0.label == "mountain_road" }) == true)

        let withoutAuto = await model.removeOrHideMediaTag(
            mediaID: row.id,
            groupKind: .picture,
            label: "mountain_road"
        )
        #expect(withoutAuto?.tags.contains(where: { $0.groupKind == .picture && $0.label == "mountain_road" }) == false)

        let withoutKeyword = await model.removeOrHideMediaTag(
            mediaID: row.id,
            groupKind: .keyword,
            label: "monsoon"
        )
        #expect(withoutKeyword?.tags.contains(where: { $0.groupKind == .keyword && $0.label == "monsoon" }) == false)

        // Ensure drive was never touched and notifications fired for every mutation
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(mutationNotifications.withLock { $0 } == 8)

        // Verify persistence from a fresh store read
        let reloaded = try store.fetchMediaDetail(mediaID: row.id)
        #expect(reloaded?.isFavorite == true)
        #expect(reloaded?.isHidden == true)
        #expect(reloaded?.locationOverridden == true)
        #expect(reloaded?.effectiveCoordinate == nil)
        #expect(reloaded?.storyText == "Sunset ride up the ghats")
    }
}
