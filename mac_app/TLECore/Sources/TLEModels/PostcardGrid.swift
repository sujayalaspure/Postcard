// Value types for Postcard V2's paged media grid and filtering APIs.

import Foundation

public enum MediaKindFilter: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case all
    case photos
    case videos

    public var id: String { rawValue }

    public var mediaKind: MediaKind? {
        switch self {
        case .all: return nil
        case .photos: return .photo
        case .videos: return .video
        }
    }
}

public enum GPSLocationFilter: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case all
    case realOnly
    case withInferred

    public var id: String { rawValue }
}

public enum MediaGridSort: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case newestFirst
    case oldestFirst

    public var id: String { rawValue }
}

public struct MediaGridFilter: Codable, Sendable, Hashable {
    public var years: Set<Int>
    public var months: Set<Int>      // 1...12
    public var kind: MediaKindFilter
    public var includeHidden: Bool
    public var gpsFilter: GPSLocationFilter
    public var placeID: Int64?
    public var query: String?
    /// Only media every one of these subjects appears in (see `Subject`).
    public var subjectIDs: Set<Int64>

    public init(
        years: Set<Int> = [],
        months: Set<Int> = [],
        kind: MediaKindFilter = .all,
        includeHidden: Bool = false,
        gpsFilter: GPSLocationFilter = .all,
        placeID: Int64? = nil,
        query: String? = nil,
        subjectIDs: Set<Int64> = []
    ) {
        self.years = years
        self.months = months
        self.kind = kind
        self.includeHidden = includeHidden
        self.gpsFilter = gpsFilter
        self.placeID = placeID
        self.query = query
        self.subjectIDs = subjectIDs
    }
}

public struct MediaGridRow: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var path: String
    public var kind: MediaKind
    public var size: Int64
    public var mtime: Double
    public var capturedLocal: String?
    public var durationSec: Double?
    public var gpsSource: GPSSource?
    public var locationOverridden: Bool
    public var isFavorite: Bool
    public var isHidden: Bool
    public var placeID: Int64?
    public var placeName: String?
    /// width / height; nil or <= 0 when not known yet.
    public var aspect: Double?

    public init(
        id: Int64,
        path: String,
        kind: MediaKind,
        size: Int64,
        mtime: Double,
        capturedLocal: String? = nil,
        durationSec: Double? = nil,
        gpsSource: GPSSource? = nil,
        locationOverridden: Bool = false,
        isFavorite: Bool = false,
        isHidden: Bool = false,
        placeID: Int64? = nil,
        placeName: String? = nil,
        aspect: Double? = nil
    ) {
        self.id = id
        self.path = path
        self.kind = kind
        self.size = size
        self.mtime = mtime
        self.capturedLocal = capturedLocal
        self.durationSec = durationSec
        self.gpsSource = gpsSource
        self.locationOverridden = locationOverridden
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.placeID = placeID
        self.placeName = placeName
        self.aspect = aspect
    }
}

public struct YearOffset: Codable, Sendable, Hashable {
    public var year: Int
    public var firstIndex: Int
    public var count: Int

    public init(year: Int, firstIndex: Int, count: Int) {
        self.year = year
        self.firstIndex = firstIndex
        self.count = count
    }
}
