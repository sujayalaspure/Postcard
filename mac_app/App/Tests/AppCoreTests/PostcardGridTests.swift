import Foundation
import Testing
import TLEModels
import TLEStore
@testable import AppCore

private func makeGridTestDBURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tle-app-grid-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("library.sqlite")
}

@Suite struct PostcardGridTests {
    @Test @MainActor func pagedQueriesCountAndYearOffsetsRespectFilters() async throws {
        let dbURL = makeGridTestDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        let store = try LibraryStore(url: dbURL)
        try store.addFolder(path: "/trips")
        try store.upsertMedia([
            MediaRecord(
                file: MediaFile(path: "/trips/2023_a.jpg", size: 100, mtime: 1, kind: .photo),
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 12.9, longitude: 77.6),
                    gpsSource: .metadata,
                    captured: LocalDateTime(year: 2023, month: 4, day: 10, hour: 9)
                )
            ),
            MediaRecord(
                file: MediaFile(path: "/trips/2024_a.mov", size: 200, mtime: 2, kind: .video),
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 15.1, longitude: 74.0),
                    gpsSource: .inferred,
                    captured: LocalDateTime(year: 2024, month: 8, day: 20, hour: 17)
                )
            ),
            MediaRecord(
                file: MediaFile(path: "/trips/2024_b.jpg", size: 300, mtime: 3, kind: .photo),
                metadata: ExtractedMetadata(
                    coordinate: nil,
                    gpsSource: nil,
                    captured: LocalDateTime(year: 2024, month: 8, day: 21, hour: 11)
                )
            ),
            MediaRecord(
                file: MediaFile(path: "/trips/2025_a.jpg", size: 400, mtime: 4, kind: .photo),
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 18.5, longitude: 73.8),
                    gpsSource: .metadata,
                    captured: LocalDateTime(year: 2025, month: 1, day: 5, hour: 8)
                )
            ),
        ], folderPath: "/trips")

        let model = AppModel()
        model.settings.visualSearchEnabled = false
        model.settings.geocodingEnabled = false
        model.settings.autoPlaceCovers = false
        model.load(databaseURL: dbURL)

        let allFilter = model.makeMediaGridFilter()
        let meta = await model.loadGridMetadata(filter: allFilter, sort: .newestFirst)
        #expect(meta.totalCount == 4)
        #expect(meta.yearOffsets == [
            YearOffset(year: 2025, firstIndex: 0, count: 1),
            YearOffset(year: 2024, firstIndex: 1, count: 2),
            YearOffset(year: 2023, firstIndex: 3, count: 1),
        ])

        let page0 = await model.loadMediaPage(filter: allFilter, sort: .newestFirst, limit: 2, offset: 0)
        let page1 = await model.loadMediaPage(filter: allFilter, sort: .newestFirst, limit: 2, offset: 2)
        #expect(page0.map(\.path) == ["/trips/2025_a.jpg", "/trips/2024_b.jpg"])
        #expect(page1.map(\.path) == ["/trips/2024_a.mov", "/trips/2023_a.jpg"])

        // Filter inherited from model.filter (Year / Month)
        model.filter = PlaceFilter(years: [2024], months: [8])
        let year2024Filter = model.makeMediaGridFilter(kind: .videos, gpsFilter: .withInferred)
        #expect(year2024Filter.years == [2024])
        #expect(year2024Filter.months == [8])

        let videoCount = await model.countMedia(filter: year2024Filter)
        #expect(videoCount == 1)

        let videoPage = await model.loadMediaPage(filter: year2024Filter, sort: .oldestFirst, limit: 10, offset: 0)
        #expect(videoPage.count == 1)
        #expect(videoPage[0].path == "/trips/2024_a.mov")
        #expect(videoPage[0].gpsSource == .inferred)

        // Real-only GPS excludes inferred video and ungeotagged photo
        model.filter = PlaceFilter()
        let realOnly = model.makeMediaGridFilter(gpsFilter: .realOnly)
        let realOffsets = await model.loadYearOffsets(filter: realOnly, sort: .oldestFirst)
        #expect(realOffsets == [
            YearOffset(year: 2023, firstIndex: 0, count: 1),
            YearOffset(year: 2025, firstIndex: 1, count: 1),
        ])
    }
}
