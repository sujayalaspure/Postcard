// Place ("stop") notes and cover photos. Places are rebuilt on every scan (new ids), so
// annotations are keyed by cluster id + month, falling back to the nearest place in the same
// month within 3 km (the same rule used to carry place names over).

import Foundation
import TLEModels

public struct PlaceAnnotation: Codable, Sendable, Hashable {
    public var clusterID: String
    public var month: String
    public var latitude: Double
    public var longitude: Double
    public var note: String?
    public var coverPath: String?

    public init(clusterID: String, month: String, latitude: Double, longitude: Double,
                note: String? = nil, coverPath: String? = nil) {
        self.clusterID = clusterID
        self.month = month
        self.latitude = latitude
        self.longitude = longitude
        self.note = note
        self.coverPath = coverPath
    }

    public var isEmpty: Bool { (note ?? "").isEmpty && coverPath == nil }

    public static let settingsKey = "place_annotations"
}

enum PlaceAnnotationMatcher {
    static let maxDistanceKm = 3.0

    /// place id -> index into `saved`.
    static func match(_ saved: [PlaceAnnotation], to places: [PlaceSummary]) -> [Int64: Int] {
        let exact = Dictionary(places.map { ("\($0.clusterID)|\($0.month)", $0) }, uniquingKeysWith: { a, _ in a })
        let byMonth = Dictionary(grouping: places, by: \.month)
        var result: [Int64: Int] = [:]
        for (i, a) in saved.enumerated() {
            if let p = exact["\(a.clusterID)|\(a.month)"], result[p.id] == nil {
                result[p.id] = i
                continue
            }
            let here = Coordinate(latitude: a.latitude, longitude: a.longitude)
            let nearest = (byMonth[a.month] ?? [])
                .filter { result[$0.id] == nil }
                .map { ($0, haversineKm(here, Coordinate(latitude: $0.latitude, longitude: $0.longitude))) }
                .filter { $0.1 <= maxDistanceKm }
                .min { $0.1 < $1.1 }
            if let p = nearest?.0 { result[p.id] = i }
        }
        return result
    }
}
