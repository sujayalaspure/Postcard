import Testing
import Foundation
import TLEModels
@testable import TLEExtraction

@Suite struct ClusteringTests {
    static func city(_ lat: Double, _ lon: Double, n: Int, spreadKm: Double, seed: UInt64) -> [Coordinate] {
        var g = SeededRNG(seed: seed)
        return (0..<n).map { _ in
            Coordinate(latitude: lat + (Double.random(in: -1...1, using: &g)) * spreadKm / 111,
                       longitude: lon + (Double.random(in: -1...1, using: &g)) * spreadKm / 111)
        }
    }

    @Test func orderIndependent() {
        let pts = Self.city(14.09, 74.49, n: 300, spreadKm: 15, seed: 1)
            + Self.city(15.5, 73.8, n: 300, spreadKm: 8, seed: 2)
        let c = DensityClusterer(radiusKm: 10)
        let base = c.cluster(pts)
        var byPoint: [Coordinate: String] = [:]
        for (p, l) in zip(pts, base.labels) { byPoint[p] = l }
        var rng = SeededRNG(seed: 99)
        for _ in 0..<5 {
            let idx = Array(pts.indices).shuffled(using: &rng)
            let shuffled = idx.map { pts[$0] }
            let out = c.cluster(shuffled)
            #expect(out.centers == base.centers)
            for (p, l) in zip(shuffled, out.labels) { #expect(byPoint[p] == l) }
        }
    }

    @Test func dateLinePairSameCluster() {
        let out = DensityClusterer(radiusKm: 10).cluster([
            Coordinate(latitude: 0.5, longitude: 179.99), Coordinate(latitude: 0.5, longitude: -179.99)])
        #expect(out.labels[0] == out.labels[1])
        #expect(out.centers.count == 1)
    }

    @Test func maxMemberDistanceWithinRadius() {
        let pts = Self.city(14.09, 74.49, n: 800, spreadKm: 40, seed: 5)
        let out = DensityClusterer(radiusKm: 10).cluster(pts)
        for (p, l) in zip(pts, out.labels) {
            #expect(Haversine.distanceKm(p, out.centers[l]!) <= 10.0 + 0.2)
        }
    }

    @Test func twoCitiesSeparate() {
        // ~100 km apart along a meridian
        let a = Coordinate(latitude: 10.0, longitude: 76.0), b = Coordinate(latitude: 10.9, longitude: 76.0)
        #expect(Haversine.distanceKm(a, b) > 95)
        let pts = [a, a, Coordinate(latitude: 10.01, longitude: 76.0), b, b]
        let out = DensityClusterer(radiusKm: 10).cluster(pts)
        #expect(out.centers.count == 2)
        #expect(out.labels[0] == out.labels[2] && out.labels[0] != out.labels[3])
        #expect(out.labels[0].hasPrefix("cluster_10.0"))
    }

    @Test func empty() {
        let out = DensityClusterer(radiusKm: 10).cluster([])
        #expect(out.labels.isEmpty && out.centers.isEmpty)
    }

    @Test func performance15k() {
        var pts: [Coordinate] = []
        for k in 0..<40 {
            pts += Self.city(Double(k) * 0.9 - 20, Double(k) * 1.7 - 40, n: 375, spreadKm: 12, seed: UInt64(k + 10))
        }
        let t0 = ContinuousClock.now
        let out = DensityClusterer(radiusKm: 10).cluster(pts)
        let d = ContinuousClock.now - t0
        print("CLUSTER_PERF points=\(pts.count) clusters=\(out.centers.count) time=\(d)")
        #expect(out.labels.count == 15000)
        #expect(d < .seconds(5))
    }

    @Test func placeBuilderGroupsByMonth() {
        let recs = [
            rec("/a", lat: 10, lon: 76, at: LocalDateTime(year: 2025, month: 5, day: 1, hour: 9)),
            rec("/b", lat: 10.001, lon: 76, at: LocalDateTime(year: 2025, month: 5, day: 2, hour: 9)),
            rec("/c", lat: 10, lon: 76.001, at: LocalDateTime(year: 2025, month: 6, day: 2, hour: 9)),
            rec("/d", lat: 10, lon: 76, at: nil),
            rec("/e", at: dt(9, 0)),
        ]
        let places = PlaceBuilder.build(records: recs, inferred: [:], radiusKm: 10)
        #expect(places.count == 2)
        #expect(places[0].month == "2025-05" && places[0].mediaPaths == ["/a", "/b"])
        #expect(places[0].firstCaptured?.day == 1 && places[0].lastCaptured?.day == 2)
        #expect(abs(places[0].center.latitude - 10.0005) < 1e-6)
        #expect(places[1].month == "2025-06" && places[1].mediaPaths == ["/c"])
    }
}

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
