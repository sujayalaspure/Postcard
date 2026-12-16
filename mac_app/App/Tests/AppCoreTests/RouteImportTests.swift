import Foundation
import Testing
import TLEModels
import TLEStore
@testable import AppCore

private func makeRouteTestDBURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tle-route-import-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("library.sqlite")
}

@Suite struct RouteImportTests {
    @Test func parsesGPXTrackRouteAndWaypoint() throws {
        let gpxTrack = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="PostcardTest">
          <metadata><name>Coastal Ride</name></metadata>
          <trk>
            <name>Gokarna to Kumta</name>
            <trkseg>
              <trkpt lat="14.5479" lon="74.3188"><ele>12.5</ele><time>2025-03-10T07:30:00Z</time></trkpt>
              <trkpt lat="14.5479" lon="74.3188"><ele>12.5</ele><time>2025-03-10T07:30:05Z</time></trkpt>
              <trkpt lat="14.4264" lon="74.4184"><ele>18.0</ele><time>2025-03-10T08:45:00Z</time></trkpt>
            </trkseg>
          </trk>
        </gpx>
        """
        let parsedTrack = try RouteImportService.parseGPX(data: Data(gpxTrack.utf8))
        #expect(parsedTrack.name == "Gokarna to Kumta")
        #expect(parsedTrack.sourceFormat == .gpx)
        #expect(parsedTrack.points.count == 2) // consecutive duplicate collapsed
        #expect(parsedTrack.startedAt == "2025-03-10T07:30:00Z")
        #expect(parsedTrack.endedAt == "2025-03-10T08:45:00Z")
        #expect(parsedTrack.points[0].elevation == 12.5)

        let gpxRoute = """
        <gpx version="1.1">
          <rte>
            <name>Planned Route</name>
            <rtept lat="12.9716" lon="77.5946"><time>2025-04-01T06:00:00Z</time></rtept>
            <rtept lat="13.3409" lon="74.7421"><time>2025-04-01T14:00:00Z</time></rtept>
          </rte>
        </gpx>
        """
        let parsedRoute = try RouteImportService.parseGPX(data: Data(gpxRoute.utf8))
        #expect(parsedRoute.name == "Planned Route")
        #expect(parsedRoute.points.count == 2)

        let gpxWaypoints = """
        <gpx version="1.1">
          <wpt lat="15.2993" lon="74.1240"><name>Stop 1</name></wpt>
          <wpt lat="15.4909" lon="73.8278"><name>Stop 2</name></wpt>
        </gpx>
        """
        let parsedWpt = try RouteImportService.parseGPX(data: Data(gpxWaypoints.utf8), defaultName: "Goa Waypoints")
        #expect(parsedWpt.name == "Goa Waypoints")
        #expect(parsedWpt.points.count == 2)
    }

    @Test func parsesAllGoogleTimelineFormats() throws {
        // 1. Modern semanticSegments format with degree latLng strings
        let semanticJSON = """
        {
          "semanticSegments": [
            {
              "startTime": "2025-02-01T08:00:00+05:30",
              "endTime": "2025-02-01T09:00:00+05:30",
              "timelinePath": [
                { "point": "12.9716°, 77.5946°", "time": "2025-02-01T08:05:00+05:30" },
                { "point": "13.0827°, 80.2707°", "time": "2025-02-01T08:55:00+05:30" }
              ]
            },
            {
              "startTime": "2025-02-01T10:00:00+05:30",
              "visit": {
                "topCandidate": {
                  "placeLocation": { "latLng": "13.1000°, 80.2900°" }
                }
              }
            }
          ]
        }
        """
        let parsedSemantic = try RouteImportService.parseGoogleTimeline(
            data: Data(semanticJSON.utf8),
            defaultName: "Chennai Ride"
        )
        #expect(parsedSemantic.sourceFormat == .googleTimeline)
        #expect(parsedSemantic.name == "Chennai Ride")
        #expect(parsedSemantic.points.count == 3)
        #expect(abs(parsedSemantic.points[0].latitude - 12.9716) < 0.0001)
        #expect(abs(parsedSemantic.points[0].longitude - 77.5946) < 0.0001)

        // 2. Semantic Location History timelineObjects (E7 coordinates)
        let objectsJSON = """
        {
          "timelineObjects": [
            {
              "activitySegment": {
                "startLocation": { "latitudeE7": 152993000, "longitudeE7": 741240000 },
                "endLocation": { "latitudeE7": 154909000, "longitudeE7": 738278000 },
                "duration": {
                  "startTimestamp": "2024-11-10T06:00:00Z",
                  "endTimestamp": "2024-11-10T07:30:00Z"
                },
                "waypointPath": {
                  "waypoints": [
                    { "latE7": 153800000, "lngE7": 739800000 }
                  ]
                }
              }
            },
            {
              "placeVisit": {
                "location": { "latitudeE7": 155900000, "longitudeE7": 737400000 },
                "duration": { "startTimestamp": "2024-11-10T08:00:00Z" }
              }
            }
          ]
        }
        """
        let parsedObjects = try RouteImportService.parseGoogleTimeline(data: Data(objectsJSON.utf8))
        #expect(parsedObjects.points.count == 4)
        #expect(abs(parsedObjects.points[0].latitude - 15.2993) < 0.0001)
        #expect(abs(parsedObjects.points[1].latitude - 15.38) < 0.0001)
        #expect(parsedObjects.startedAt == "2024-11-10T06:00:00Z")

        // 3. Raw Records.json locations array
        let locationsJSON = """
        {
          "locations": [
            { "latitudeE7": 185204000, "longitudeE7": 738567000, "timestampMs": "1700000000000" },
            { "latitudeE7": 190760000, "longitudeE7": 728777000, "timestamp": "2023-11-15T10:00:00Z" }
          ]
        }
        """
        let parsedLocations = try RouteImportService.parseGoogleTimeline(data: Data(locationsJSON.utf8))
        #expect(parsedLocations.points.count == 2)
        #expect(parsedLocations.startedAt != nil)
        #expect(parsedLocations.endedAt == "2023-11-15T10:00:00Z")
    }

    @Test func rejectsEmptyOrMalformedRoutes() throws {
        let emptyGPX = "<gpx version=\"1.1\"></gpx>"
        #expect(throws: RouteImportError.emptyRoute) {
            _ = try RouteImportService.parseGPX(data: Data(emptyGPX.utf8))
        }

        let emptyJSON = #"{"semanticSegments":[]}"#
        #expect(throws: RouteImportError.emptyRoute) {
            _ = try RouteImportService.parseGoogleTimeline(data: Data(emptyJSON.utf8))
        }

        #expect(throws: RouteImportError.self) {
            _ = try RouteImportService.parse(data: Data("not a route".utf8), fileName: "notes.txt")
        }
    }

    @Test func persistsImportedRoutesInSQLiteAndQueriesMapHelpers() async throws {
        let dbURL = makeRouteTestDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent()) }

        let store = try LibraryStore(url: dbURL)
        let service = RouteImportService(store: store)

        let gpx = """
        <gpx version="1.1">
          <trk>
            <name>Konkan Loop</name>
            <trkseg>
              <trkpt lat="14.5479" lon="74.3188"><time>2025-03-10T07:30:00Z</time></trkpt>
              <trkpt lat="14.4264" lon="74.4184"><time>2025-03-10T08:45:00Z</time></trkpt>
            </trkseg>
          </trk>
        </gpx>
        """
        let inserted = try service.importData(
            Data(gpx.utf8),
            fileName: "konkan.gpx",
            tripID: "2025-03-10T07:00:00"
        )
        #expect(inserted.id > 0)
        #expect(inserted.name == "Konkan Loop")
        #expect(inserted.sourceFormat == .gpx)
        #expect(inserted.tripID == "2025-03-10T07:00:00")

        let allRoutes = try service.fetchAllRoutes()
        #expect(allRoutes.count == 1)
        #expect(allRoutes[0].points.count == 2)

        try service.assignRoute(id: inserted.id, toTripID: "trip-2")
        let trip2Routes = try service.fetchRoutes(tripID: "trip-2")
        #expect(trip2Routes.count == 1)

        try service.deleteRoute(id: inserted.id)
        #expect(try service.fetchAllRoutes().isEmpty)

        // Verify map GPS breakdown, zone bounds, and cross-year queries
        try store.addFolder(path: "/photos")
        try store.upsertMedia([
            MediaRecord(
                file: MediaFile(path: "/photos/exact.jpg", size: 100, mtime: 1, kind: .photo),
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 14.55, longitude: 74.32),
                    gpsSource: .metadata,
                    captured: LocalDateTime(year: 2024, month: 3, day: 10, hour: 9)
                )
            ),
            MediaRecord(
                file: MediaFile(path: "/photos/inferred.mov", size: 200, mtime: 2, kind: .video),
                metadata: ExtractedMetadata(
                    coordinate: Coordinate(latitude: 14.551, longitude: 74.321),
                    gpsSource: .inferred,
                    captured: LocalDateTime(year: 2025, month: 3, day: 11, hour: 10)
                )
            ),
        ], folderPath: "/photos")
        try store.replacePlaces([
            PlaceRecord(
                clusterID: "gokarna",
                month: "2024-03",
                center: Coordinate(latitude: 14.55, longitude: 74.32),
                mediaPaths: ["/photos/exact.jpg"],
                firstCaptured: LocalDateTime(year: 2024, month: 3, day: 10, hour: 9),
                lastCaptured: LocalDateTime(year: 2024, month: 3, day: 10, hour: 9)
            ),
            PlaceRecord(
                clusterID: "gokarna",
                month: "2025-03",
                center: Coordinate(latitude: 14.551, longitude: 74.321),
                mediaPaths: ["/photos/inferred.mov"],
                firstCaptured: LocalDateTime(year: 2025, month: 3, day: 11, hour: 10),
                lastCaptured: LocalDateTime(year: 2025, month: 3, day: 11, hour: 10)
            ),
        ])

        let places = try store.makeQueries().allPlaces()
        #expect(places.count == 2)

        let gpsMap = try service.fetchPlaceGPSMap(filter: PlaceFilter(), kind: .all)
        #expect(gpsMap[places[0].id]?.exactCount == 1)
        #expect(gpsMap[places[0].id]?.inferredCount == 0)
        #expect(gpsMap[places[1].id]?.exactCount == 0)
        #expect(gpsMap[places[1].id]?.inferredCount == 1)

        let drawerStats = try service.fetchDrawerStats(
            placeIDs: places.map(\.id),
            filter: MediaGridFilter()
        )
        #expect(drawerStats.totalCount == 2)
        #expect(drawerStats.exactCount == 1)
        #expect(drawerStats.inferredCount == 1)
        #expect(drawerStats.photoCount == 1)
        #expect(drawerStats.videoCount == 1)

        let zone = MapZoneBounds(minLat: 14.50, maxLat: 14.60, minLon: 74.30, maxLon: 74.35)
        let zoneMarkers = try service.fetchMediaMarkersInBounds(bounds: zone, filter: MediaGridFilter(), limit: 50)
        #expect(zoneMarkers.count == 2)
        let zonePlaceIDs = try service.fetchPlaceIDsInZone(bounds: zone, filter: MediaGridFilter())
        #expect(Set(zonePlaceIDs) == Set(places.map(\.id)))

        let crossYear = try service.fetchCrossYearMedia(placeIDs: places.map(\.id))
        #expect(crossYear.count == 2)
    }
}
