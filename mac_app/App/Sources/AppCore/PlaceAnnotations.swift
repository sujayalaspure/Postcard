// Place ("stop") notes and cover photos. Places are rebuilt on every scan (new ids), so
// annotations are keyed by cluster id + month, falling back to the nearest place in the same
// month within 3 km (the same rule used to carry place names over).

import Foundation
import TLEModels

public enum PlaceCoverSource: String, Codable, Sendable, Hashable {
    case manual
    case auto
    case dismissed
}

public struct PlaceAnnotation: Codable, Sendable, Hashable {
    public var clusterID: String
    public var month: String
    public var latitude: Double
    public var longitude: Double
    public var note: String?
    public var coverPath: String?
    public var coverSource: PlaceCoverSource?
    /// True when an `.auto` cover was chosen from visual-index signals.
    public var coverIsVisual: Bool?

    public init(clusterID: String, month: String, latitude: Double, longitude: Double,
                note: String? = nil, coverPath: String? = nil,
                coverSource: PlaceCoverSource? = nil, coverIsVisual: Bool? = nil) {
        self.clusterID = clusterID
        self.month = month
        self.latitude = latitude
        self.longitude = longitude
        self.note = note
        self.coverPath = coverPath
        self.coverSource = coverSource ?? (coverPath != nil ? .manual : nil)
        self.coverIsVisual = coverIsVisual
    }

    private enum CodingKeys: String, CodingKey {
        case clusterID, month, latitude, longitude, note, coverPath, coverSource, coverIsVisual
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clusterID = try c.decode(String.self, forKey: .clusterID)
        month = try c.decode(String.self, forKey: .month)
        latitude = try c.decode(Double.self, forKey: .latitude)
        longitude = try c.decode(Double.self, forKey: .longitude)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        coverPath = try c.decodeIfPresent(String.self, forKey: .coverPath)
        let decodedSource = try c.decodeIfPresent(PlaceCoverSource.self, forKey: .coverSource)
        coverSource = decodedSource ?? (coverPath != nil ? .manual : nil)
        coverIsVisual = try c.decodeIfPresent(Bool.self, forKey: .coverIsVisual)
    }

    public var isEmpty: Bool { (note ?? "").isEmpty && coverPath == nil && coverSource != .dismissed }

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
