import Testing
import TLEModels
import TLEStore
@testable import AppCore

private func place(_ id: Int64, _ lat: Double) -> PlaceSummary {
    PlaceSummary(id: id, clusterID: "\(id)", month: "2025-10", latitude: lat, longitude: 77, name: nil, country: nil,
                 nameIsManual: false, mediaCount: 1, photoCount: 1, videoCount: 0, firstCaptured: nil, lastCaptured: nil)
}

@Test func manualTripUsesFolderAndDatesAndReplacesOverlappingDetectedTrip() {
    let places = [place(1, 12), place(2, 13), place(3, 14)]
    let timeline = TimedPoint.parse([
        TimelinePoint(placeID: 1, capturedLocal: "2025-10-01T09:00:00", path: "/P/Wayanad/a.jpg"),
        TimelinePoint(placeID: 1, capturedLocal: "2025-10-01T10:00:00", path: "/P/WayanadX/e.jpg"),   // sibling, not inside
        TimelinePoint(placeID: 2, capturedLocal: "2025-10-02T09:00:00", path: "/P/Other/b.jpg"),      // other folder
        TimelinePoint(placeID: 3, capturedLocal: "2025-10-03T09:00:00", path: "/P/Wayanad/c.jpg"),
        TimelinePoint(placeID: 2, capturedLocal: "2025-10-09T09:00:00", path: "/P/Wayanad/d.jpg"),    // after end date
    ])  // capture order, as visitTimeline() returns it
    let names = [
        TripName(start: "2025-10-01T00:00:00", end: "2025-10-05T23:59:59", name: "Wayanad", folder: "/P/Wayanad"),
        TripName(start: "2025-12-01T00:00:00", end: "2025-12-02T23:59:59", name: "Empty", folder: "/P/None"),
    ]
    let manual = TripBuilder.manual(names, timeline: timeline, places: places)
    #expect(manual.count == 2)
    #expect(manual[0].stops.map(\.placeID) == [1, 3])
    #expect(manual[0].name == "Wayanad" && manual[0].folder == "/P/Wayanad" && manual[0].annotationIndex == 0)
    #expect(manual[1].stops.isEmpty && manual[1].start == "2025-12-01T00:00:00")

    let detected = TripBuilder.build(timeline: timeline, places: places, gapHours: 36, minDistanceKm: 0)
    #expect(!detected.isEmpty)
    let merged = TripBuilder.merge(detected: detected, manual: manual)
    #expect(merged.map(\.name) == ["Wayanad", "Empty"])        // overlapping detected trip dropped
    #expect(merged.map(\.colorIndex) == [0, 1])

    // Manual names are never attached to detected trips.
    var again = detected
    TripNameMatcher.apply(names, to: &again)
    #expect(again.allSatisfy { $0.name == nil })
}
