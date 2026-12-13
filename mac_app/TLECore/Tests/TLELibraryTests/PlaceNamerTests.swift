import Foundation
import Testing
import TLEModels
import TLEStore
@testable import TLELibrary

private func tempDBURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tle-lib-test-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("library.sqlite")
}

private func media(_ path: String, lat: Double, lon: Double, year: Int, month: Int, day: Int) -> MediaRecord {
    MediaRecord(
        file: MediaFile(path: path, size: 100, mtime: 1_700_000_000, kind: .photo),
        metadata: ExtractedMetadata(
            coordinate: Coordinate(latitude: lat, longitude: lon),
            gpsSource: .metadata,
            captured: LocalDateTime(year: year, month: month, day: day, hour: 12, minute: 0, second: 0),
            utcOffsetMinutes: 330,
            dateSource: .exifOriginal))
}

private func makePlace(_ clusterID: String, _ month: String, _ lat: Double, _ lon: Double, _ paths: [String]) -> PlaceRecord {
    PlaceRecord(clusterID: clusterID, month: month, center: Coordinate(latitude: lat, longitude: lon),
                mediaPaths: paths, firstCaptured: nil, lastCaptured: nil)
}

@Suite struct PlaceNamerTests {
    @Test func concurrentReplacePlacesDoesNotMisnameShiftedIDs() async throws {
        let store = try LibraryStore(url: tempDBURL())
        try store.addFolder(path: "/trip")
        try store.upsertMedia([
            media("/trip/bihar.jpg", lat: 25.70, lon: 84.80, year: 2026, month: 3, day: 15),
            media("/trip/bengaluru.jpg", lat: 13.08, lon: 77.81, year: 2026, month: 10, day: 18),
        ], folderPath: "/trip")
        try store.replacePlaces([
            makePlace("cluster_25.70_84.80", "2026-03", 25.70, 84.80, ["/trip/bihar.jpg"]),
            makePlace("cluster_13.08_77.81", "2026-10", 13.08, 77.81, ["/trip/bengaluru.jpg"]),
        ])

        let triggered = LockFlag()
        let namer = PlaceNamer(store: store, requestsPerMinute: 6000) { lat, _ in
            if !triggered.testAndSet() {
                // Simulate a scan rebuilding places mid-geocoding and shifting all row IDs down by 1.
                try store.upsertMedia([
                    media("/trip/maharashtra.jpg", lat: 21.03, lon: 77.91, year: 2026, month: 3, day: 10),
                ], folderPath: "/trip")
                try store.replacePlaces([
                    makePlace("cluster_21.03_77.91", "2026-03", 21.03, 77.91, ["/trip/maharashtra.jpg"]),
                    makePlace("cluster_25.70_84.80", "2026-03", 25.70, 84.80, ["/trip/bihar.jpg"]),
                    makePlace("cluster_13.08_77.81", "2026-10", 13.08, 77.81, ["/trip/bengaluru.jpg"]),
                ])
            }
            if abs(lat - 25.70) < 0.1 { return PlaceNamer.Geocoded(name: "Bhojpur", country: "India") }
            if abs(lat - 13.08) < 0.1 { return PlaceNamer.Geocoded(name: "Bengaluru", country: "India") }
            if abs(lat - 21.03) < 0.1 { return PlaceNamer.Geocoded(name: "Amravati", country: "India") }
            return PlaceNamer.Geocoded(name: "Unknown", country: nil)
        }

        let named = await namer.nameUnnamedPlaces()
        #expect(named == 2)

        let places = try store.makeQueries().allPlaces()
        let maha = try #require(places.first { $0.clusterID == "cluster_21.03_77.91" })
        let bihar = try #require(places.first { $0.clusterID == "cluster_25.70_84.80" })
        let blr = try #require(places.first { $0.clusterID == "cluster_13.08_77.81" })

        // Crucially, Bhojpur (Bihar) must NEVER be written onto Amravati (Maharashtra) even though
        // Amravati now holds old id=1, and Bengaluru must stay on 13.08, 77.81.
        #expect(maha.name == nil)
        #expect(bihar.name == "Bhojpur")
        #expect(blr.name == "Bengaluru")
    }

    @Test func clusterCacheRespectsDistanceGuard() async throws {
        let store = try LibraryStore(url: tempDBURL())
        try store.addFolder(path: "/trip")
        try store.upsertMedia([
            media("/trip/a.jpg", lat: 12.98, lon: 77.74, year: 2026, month: 1, day: 1),
            media("/trip/b.jpg", lat: 25.70, lon: 84.80, year: 2026, month: 3, day: 1),
        ], folderPath: "/trip")
        try store.replacePlaces([
            makePlace("cluster_shared", "2026-01", 12.98, 77.74, ["/trip/a.jpg"]),
            makePlace("cluster_shared", "2026-03", 25.70, 84.80, ["/trip/b.jpg"]),
        ])
        let first = try #require(try store.makeQueries().listPlaces(year: 2026, month: 1, nameContains: nil).first)
        try store.setPlaceName(id: first.id, name: "Bengaluru", country: "India")

        let namer = PlaceNamer(store: store, requestsPerMinute: 6000) { lat, _ in
            PlaceNamer.Geocoded(name: abs(lat - 25.70) < 0.1 ? "Bhojpur" : "Other", country: "India")
        }
        let named = await namer.nameUnnamedPlaces()
        #expect(named == 1)
        let march = try #require(try store.makeQueries().listPlaces(year: 2026, month: 3, nameContains: nil).first)
        #expect(march.name == "Bhojpur")
    }

    @Test func cancellationStopsPromptly() async throws {
        let store = try LibraryStore(url: tempDBURL())
        try store.addFolder(path: "/trip")
        try store.upsertMedia([
            media("/trip/a.jpg", lat: 25.70, lon: 84.80, year: 2026, month: 3, day: 1),
        ], folderPath: "/trip")
        try store.replacePlaces([
            makePlace("cluster_25.70_84.80", "2026-03", 25.70, 84.80, ["/trip/a.jpg"]),
        ])
        let namer = PlaceNamer(store: store, requestsPerMinute: 6000) { _, _ in
            try await Task.sleep(for: .seconds(30))
            return PlaceNamer.Geocoded(name: "Late", country: nil)
        }
        let task = Task { await namer.nameUnnamedPlaces() }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let named = await task.value
        #expect(named == 0)
    }
}

private final class LockFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func testAndSet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let prev = value
        value = true
        return prev
    }
}
