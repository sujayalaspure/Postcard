import Foundation
import Testing
import TLELibrary
import TLEModels
import TLEStore
@testable import AppCore

private func tempDBURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tle-app-cover-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("library.sqlite")
}

private func placeRecord(_ clusterID: String, _ lat: Double, _ path: String) -> PlaceRecord {
    PlaceRecord(
        clusterID: clusterID,
        month: "2026-03",
        center: Coordinate(latitude: lat, longitude: 77.0),
        mediaPaths: [path],
        firstCaptured: LocalDateTime(year: 2026, month: 3, day: 15, hour: 10, minute: 0, second: 0),
        lastCaptured: LocalDateTime(year: 2026, month: 3, day: 15, hour: 12, minute: 0, second: 0)
    )
}

@Suite struct PlaceCoverTests {
    @Test func legacyAnnotationDecodesCoverAsManual() throws {
        let json = #"{"clusterID":"c1","month":"2026-03","latitude":14.0,"longitude":74.0,"coverPath":"/a.jpg"}"#
        let decoded = try JSONDecoder().decode(PlaceAnnotation.self, from: Data(json.utf8))
        #expect(decoded.coverPath == "/a.jpg")
        #expect(decoded.coverSource == .manual)
        #expect(!decoded.isEmpty)
    }

    @Test func legacySettingsDefaultsAutoPlaceCoversToTrue() throws {
        let json = #"{"geocodingEnabled":false}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(decoded.geocodingEnabled == false)
        #expect(decoded.autoPlaceCovers == true)
    }

    @Test @MainActor func manualAndDismissedCoversAreNeverOverwrittenByAutoCovers() throws {
        let dbURL = tempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }
        let store = try LibraryStore(url: dbURL)
        try store.addFolder(path: "/trip")
        try store.upsertMedia([
            MediaRecord(file: MediaFile(path: "/trip/p1.jpg", size: 1, mtime: 1, kind: .photo),
                        metadata: ExtractedMetadata(coordinate: Coordinate(latitude: 14.0, longitude: 77.0),
                                                    gpsSource: .metadata,
                                                    captured: LocalDateTime(year: 2026, month: 3, day: 15, hour: 10))),
            MediaRecord(file: MediaFile(path: "/trip/p2.jpg", size: 1, mtime: 1, kind: .photo),
                        metadata: ExtractedMetadata(coordinate: Coordinate(latitude: 15.0, longitude: 77.0),
                                                    gpsSource: .metadata,
                                                    captured: LocalDateTime(year: 2026, month: 3, day: 15, hour: 11))),
            MediaRecord(file: MediaFile(path: "/trip/p3.jpg", size: 1, mtime: 1, kind: .photo),
                        metadata: ExtractedMetadata(coordinate: Coordinate(latitude: 16.0, longitude: 77.0),
                                                    gpsSource: .metadata,
                                                    captured: LocalDateTime(year: 2026, month: 3, day: 15, hour: 12))),
        ], folderPath: "/trip")
        try store.replacePlaces([
            placeRecord("c1", 14.0, "/trip/p1.jpg"),
            placeRecord("c2", 15.0, "/trip/p2.jpg"),
            placeRecord("c3", 16.0, "/trip/p3.jpg"),
        ])

        let model = AppModel()
        model.settings.visualSearchEnabled = false
        model.settings.geocodingEnabled = false
        model.settings.autoPlaceCovers = false
        model.load(databaseURL: dbURL)

        let p1 = try #require(model.places.first { $0.clusterID == "c1" })
        let p2 = try #require(model.places.first { $0.clusterID == "c2" })
        let p3 = try #require(model.places.first { $0.clusterID == "c3" })

        model.setPlaceCover(p1, path: "/trip/manual.jpg")
        model.setPlaceCover(p2, path: nil) // dismissed

        #expect(model.annotation(for: p1.id)?.coverSource == .manual)
        #expect(model.annotation(for: p2.id)?.coverSource == .dismissed)
        #expect(model.placeCoverPaths[p2.id] == nil)

        // Apply initial heuristic auto-covers.
        model.applyAutoPlaceCovers([
            p1.id: PlaceCoverPick(path: "/trip/p1_auto.jpg", isVisual: false),
            p2.id: PlaceCoverPick(path: "/trip/p2_auto.jpg", isVisual: false),
            p3.id: PlaceCoverPick(path: "/trip/p3_heuristic.jpg", isVisual: false),
        ], existingAutoIDs: [])

        #expect(model.placeCoverPaths[p1.id] == "/trip/manual.jpg")
        #expect(model.placeCoverPaths[p2.id] == nil)
        #expect(model.placeCoverPaths[p3.id] == "/trip/p3_heuristic.jpg")
        #expect(model.annotation(for: p3.id)?.coverSource == .auto)
        #expect(model.annotation(for: p3.id)?.coverIsVisual == false)

        // Another heuristic pick does not replace an existing auto cover, but a visual pick upgrades it.
        model.applyAutoPlaceCovers([
            p3.id: PlaceCoverPick(path: "/trip/p3_other.jpg", isVisual: false),
        ], existingAutoIDs: [p3.id])
        #expect(model.placeCoverPaths[p3.id] == "/trip/p3_heuristic.jpg")

        model.applyAutoPlaceCovers([
            p3.id: PlaceCoverPick(path: "/trip/p3_visual.jpg", isVisual: true),
        ], existingAutoIDs: [p3.id])
        #expect(model.placeCoverPaths[p3.id] == "/trip/p3_visual.jpg")
        #expect(model.annotation(for: p3.id)?.coverIsVisual == true)

        // Disabling auto-covers clears `.auto` while keeping `.manual` and `.dismissed`.
        model.stripPlaceCovers(includingDismissed: false)
        #expect(model.placeCoverPaths[p1.id] == "/trip/manual.jpg")
        #expect(model.annotation(for: p2.id)?.coverSource == .dismissed)
        #expect(model.placeCoverPaths[p3.id] == nil)
    }
}
