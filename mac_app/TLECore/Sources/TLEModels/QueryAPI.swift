// Read-only query contract between the store (TLEStore implements it) and its consumers
// (the MCP server, the CLI, later the app). Results are plain Codable DTOs so they can be
// returned to AI agents as JSON unchanged.

import Foundation

public struct PlaceSummary: Codable, Sendable, Hashable {
    public var id: Int64
    public var clusterID: String
    public var month: String              // "YYYY-MM"
    public var latitude: Double
    public var longitude: Double
    public var name: String?
    public var country: String?
    public var nameIsManual: Bool
    public var mediaCount: Int
    public var photoCount: Int
    public var videoCount: Int
    public var firstCaptured: String?     // local ISO 8601 ("2025-05-03T19:23:49")
    public var lastCaptured: String?

    public init(id: Int64, clusterID: String, month: String, latitude: Double, longitude: Double,
                name: String?, country: String?, nameIsManual: Bool, mediaCount: Int,
                photoCount: Int, videoCount: Int, firstCaptured: String?, lastCaptured: String?) {
        self.id = id
        self.clusterID = clusterID
        self.month = month
        self.latitude = latitude
        self.longitude = longitude
        self.name = name
        self.country = country
        self.nameIsManual = nameIsManual
        self.mediaCount = mediaCount
        self.photoCount = photoCount
        self.videoCount = videoCount
        self.firstCaptured = firstCaptured
        self.lastCaptured = lastCaptured
    }
}

public struct MediaSummary: Codable, Sendable, Hashable {
    public var path: String
    public var kind: MediaKind
    public var capturedAt: String?        // ISO 8601 with offset when known
    public var latitude: Double?
    public var longitude: Double?
    public var dateSource: DateSource?
    public var gpsSource: GPSSource?
    public var placeID: Int64?
    public var size: Int64

    public init(path: String, kind: MediaKind, capturedAt: String?, latitude: Double?, longitude: Double?,
                dateSource: DateSource?, gpsSource: GPSSource?, placeID: Int64?, size: Int64) {
        self.path = path
        self.kind = kind
        self.capturedAt = capturedAt
        self.latitude = latitude
        self.longitude = longitude
        self.dateSource = dateSource
        self.gpsSource = gpsSource
        self.placeID = placeID
        self.size = size
    }
}

public struct MediaDetail: Codable, Sendable, Hashable {
    public var media: MediaSummary
    public var place: PlaceSummary?

    public init(media: MediaSummary, place: PlaceSummary?) {
        self.media = media
        self.place = place
    }
}

public struct MediaQuery: Codable, Sendable, Hashable {
    public static let maxLimit = 500

    public var placeID: Int64?
    public var dateFrom: LocalDateTime?   // inclusive, local time
    public var dateTo: LocalDateTime?     // inclusive, local time
    public var near: Coordinate?
    public var radiusKm: Double?          // required with `near`
    public var kind: MediaKind?
    public var gpsSource: GPSSource?
    public var limit: Int                 // clamped to 1...maxLimit by implementations

    public init(placeID: Int64? = nil, dateFrom: LocalDateTime? = nil, dateTo: LocalDateTime? = nil,
                near: Coordinate? = nil, radiusKm: Double? = nil, kind: MediaKind? = nil,
                gpsSource: GPSSource? = nil, limit: Int = 100) {
        self.placeID = placeID
        self.dateFrom = dateFrom
        self.dateTo = dateTo
        self.near = near
        self.radiusKm = radiusKm
        self.kind = kind
        self.gpsSource = gpsSource
        self.limit = limit
    }
}

public struct TimelineStop: Codable, Sendable, Hashable {
    public var place: PlaceSummary
    public var distanceFromPreviousKm: Double?   // nil for the first stop

    public init(place: PlaceSummary, distanceFromPreviousKm: Double?) {
        self.place = place
        self.distanceFromPreviousKm = distanceFromPreviousKm
    }
}

public struct YearSummary: Codable, Sendable, Hashable {
    public var year: Int
    public var placeCount: Int
    public var countries: [String]               // distinct non-nil place countries, sorted
    public var kmTravelled: Double               // sum of distances between places in time order
    public var busiestMonth: String?             // "YYYY-MM" with the most located media
    public var photoCount: Int
    public var videoCount: Int
    public var locatedMediaCount: Int

    public init(year: Int, placeCount: Int, countries: [String], kmTravelled: Double, busiestMonth: String?,
                photoCount: Int, videoCount: Int, locatedMediaCount: Int) {
        self.year = year
        self.placeCount = placeCount
        self.countries = countries
        self.kmTravelled = kmTravelled
        self.busiestMonth = busiestMonth
        self.photoCount = photoCount
        self.videoCount = videoCount
        self.locatedMediaCount = locatedMediaCount
    }
}

public struct FolderStatus: Codable, Sendable, Hashable {
    public var path: String
    public var volumeName: String?
    public var isOnline: Bool                    // folder path currently exists
    public var lastScanAt: String?
    public var mediaCount: Int

    public init(path: String, volumeName: String?, isOnline: Bool, lastScanAt: String?, mediaCount: Int) {
        self.path = path
        self.volumeName = volumeName
        self.isOnline = isOnline
        self.lastScanAt = lastScanAt
        self.mediaCount = mediaCount
    }
}

public struct LibraryStatus: Codable, Sendable, Hashable {
    public var schemaVersion: Int
    public var folders: [FolderStatus]
    public var totalMedia: Int
    public var locatedMedia: Int
    public var placeCount: Int
    public var lastScanAt: String?

    public init(schemaVersion: Int, folders: [FolderStatus], totalMedia: Int, locatedMedia: Int,
                placeCount: Int, lastScanAt: String?) {
        self.schemaVersion = schemaVersion
        self.folders = folders
        self.totalMedia = totalMedia
        self.locatedMedia = locatedMedia
        self.placeCount = placeCount
        self.lastScanAt = lastScanAt
    }
}

/// Result of an ad-hoc read-only SELECT. Values are rendered as text (NULL -> nil).
public struct SQLResult: Codable, Sendable, Hashable {
    public var columns: [String]
    public var rows: [[String?]]
    public var truncated: Bool                   // true if more rows existed than `limit`

    public init(columns: [String], rows: [[String?]], truncated: Bool) {
        self.columns = columns
        self.rows = rows
        self.truncated = truncated
    }
}

public enum LibraryQueryError: Error, Sendable, Equatable {
    case notReadOnly(String)                     // rejected SQL (not a single SELECT/WITH)
    case invalidArgument(String)
}

/// Read-only access to the library. Implementations must be safe to call from any thread.
public protocol LibraryQuerying: Sendable {
    func listPlaces(year: Int?, month: Int?, nameContains: String?) throws -> [PlaceSummary]
    func searchMedia(_ query: MediaQuery) throws -> [MediaSummary]
    func timeline(from: LocalDateTime, to: LocalDateTime) throws -> [TimelineStop]
    func yearSummary(year: Int) throws -> YearSummary
    func mediaDetail(path: String) throws -> MediaDetail?
    func libraryStatus() throws -> LibraryStatus
    func readOnlySQL(_ sql: String, limit: Int) throws -> SQLResult
    /// Markdown description of the database schema (served to agents as a resource).
    func schemaDocument() -> String
}

/// Settings shared by the app and the MCP server (`tle mcp`), stored in the library's `settings` table.
public enum MCPSettings {
    /// JSON bool: may agents use write tools (rename_place)? Off unless the user turns it on.
    public static let allowWritesKey = "mcp_allow_writes"
}
