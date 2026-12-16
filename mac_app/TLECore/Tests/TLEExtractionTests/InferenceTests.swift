import Testing
import TLEModels
@testable import TLEExtraction

@Suite struct InferenceTests {
    @Test func borrowsFromClosest() {
        let recs = [rec("/a", lat: 10, lon: 76, at: dt(10, 0)), rec("/b", lat: 10.01, lon: 76, at: dt(11, 0)),
                    rec("/x", at: dt(10, 10)), rec("/y", at: dt(10, 50)), rec("/far", at: dt(12, 0))]
        let r = GPSInference.infer(records: recs, windowMinutes: 30, radiusKm: 10)
        #expect(r["/x"] == Coordinate(latitude: 10, longitude: 76))
        #expect(r["/y"] == Coordinate(latitude: 10.01, longitude: 76))
        #expect(r["/far"] == nil)
        #expect(r.count == 2)
    }

    @Test func neighboursDisagreeGuard() {
        let recs = [rec("/a", lat: 10, lon: 76, at: dt(10, 0)), rec("/b", lat: 12, lon: 76, at: dt(10, 20)),
                    rec("/x", at: dt(10, 10)),
                    rec("/edge", at: dt(9, 50))]   // only /a within window -> allowed
        let r = GPSInference.infer(records: recs, windowMinutes: 30, radiusKm: 10)
        #expect(r["/x"] == nil)
        #expect(r["/edge"] == Coordinate(latitude: 10, longitude: 76))
    }

    @Test func unreliableDatesExcluded() {
        let recs = [rec("/a", lat: 10, lon: 76, at: dt(10, 0), source: .mtime),
                    rec("/b", lat: 10, lon: 76, at: dt(10, 0), source: .exifOriginal),
                    rec("/x", at: dt(10, 5), source: .tiffDateTime),   // target unreliable
                    rec("/y", at: dt(10, 5), source: .filename),
                    rec("/nodate")]
        let r = GPSInference.infer(records: recs, windowMinutes: 30, radiusKm: 10)
        #expect(r["/x"] == nil && r["/nodate"] == nil)
        #expect(r["/y"] != nil)
        // only the unreliable anchor exists -> nothing inferred
        #expect(GPSInference.infer(records: [recs[0], recs[3]], windowMinutes: 30, radiusKm: 10).isEmpty)
    }

    @Test func disabledWhenZeroWindow() {
        let recs = [rec("/a", lat: 10, lon: 76, at: dt(10, 0)), rec("/x", at: dt(10, 1))]
        #expect(GPSInference.infer(records: recs, windowMinutes: 0, radiusKm: 10).isEmpty)
    }

    @Test func detailedAnchorDeltaAndOverriddenPreservation() {
        let anchor = rec("/a", lat: 10, lon: 76, at: dt(10, 10))
        let before = rec("/before", at: dt(10, 5))
        let after = rec("/after", at: dt(10, 22))
        var clearedTarget = rec("/cleared", at: dt(10, 12))
        clearedTarget.locationOverridden = true
        var movedTarget = rec("/moved", at: dt(10, 14))
        movedTarget.locationOverridden = true
        movedTarget.manualCoordinate = Coordinate(latitude: 20, longitude: 70)
        var clearedAnchor = rec("/cleared_anchor", lat: 15, lon: 75, at: dt(10, 15))
        clearedAnchor.locationOverridden = true

        let detailed = GPSInference.inferDetailed(
            records: [anchor, before, after, clearedTarget, movedTarget, clearedAnchor],
            windowMinutes: 30,
            radiusKm: 10
        )
        #expect(detailed["/before"] == InferredLocation(
            coordinate: Coordinate(latitude: 10, longitude: 76), anchorPath: "/a", deltaSec: -300
        ))
        #expect(detailed["/after"] == InferredLocation(
            coordinate: Coordinate(latitude: 10, longitude: 76), anchorPath: "/a", deltaSec: 720
        ))
        #expect(detailed["/cleared"] == nil)
        #expect(detailed["/moved"] == nil)

        // PlaceBuilder uses manualCoordinate for movedTarget and excludes cleared items.
        let places = PlaceBuilder.build(
            records: [anchor, before, clearedTarget, movedTarget, clearedAnchor],
            inferred: detailed.mapValues(\.coordinate),
            radiusKm: 10
        )
        let allPlacedPaths = Set(places.flatMap(\.mediaPaths))
        #expect(allPlacedPaths.contains("/a"))
        #expect(allPlacedPaths.contains("/before"))
        #expect(allPlacedPaths.contains("/moved"))
        #expect(!allPlacedPaths.contains("/cleared"))
        #expect(!allPlacedPaths.contains("/cleared_anchor"))
    }
}
