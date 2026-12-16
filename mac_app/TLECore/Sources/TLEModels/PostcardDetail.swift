// Value types for Postcard V2's clip/photo detail view, tags, and non-destructive SQLite edits.

import Foundation

/// Tag categories shown in the Postcard V2 detail inspector.
public enum MediaTagGroup: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case keyword
    case action
    case picture
    case sound

    public var id: String { rawValue }
}

/// A tag attached to a media item in `media_tags` (or surfaced from Vision `frame_tags`).
public struct MediaTag: Codable, Sendable, Hashable {
    public var mediaID: Int64
    public var groupKind: MediaTagGroup
    public var label: String
    public var isManual: Bool
    public var isHidden: Bool

    public init(
        mediaID: Int64,
        groupKind: MediaTagGroup,
        label: String,
        isManual: Bool = false,
        isHidden: Bool = false
    ) {
        self.mediaID = mediaID
        self.groupKind = groupKind
        self.label = label
        self.isManual = isManual
        self.isHidden = isHidden
    }
}

/// Full Postcard V2 detail payload for one photo or video in the library.
public struct PostcardMediaDetail: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var folderID: Int64?
    public var path: String
    public var kind: MediaKind
    public var size: Int64
    public var mtime: Double
    public var cameraModel: String?
    public var durationSec: Double?
    public var capturedAt: String?
    public var capturedLocal: String?
    public var lat: Double?
    public var lon: Double?
    public var manualLat: Double?
    public var manualLon: Double?
    public var locationOverridden: Bool
    public var gpsSource: GPSSource?
    public var inferredAnchorID: Int64?
    public var inferredAnchorPath: String?
    public var inferredAnchorCapturedLocal: String?
    public var inferredDeltaSec: Int?
    public var placeID: Int64?
    public var placeName: String?
    public var isFavorite: Bool
    public var isHidden: Bool
    public var storyText: String?
    public var storyEdited: Bool
    public var transcriptText: String?
    public var ocrText: String?
    public var tags: [MediaTag]

    public init(
        id: Int64,
        folderID: Int64? = nil,
        path: String,
        kind: MediaKind,
        size: Int64,
        mtime: Double,
        cameraModel: String? = nil,
        durationSec: Double? = nil,
        capturedAt: String? = nil,
        capturedLocal: String? = nil,
        lat: Double? = nil,
        lon: Double? = nil,
        manualLat: Double? = nil,
        manualLon: Double? = nil,
        locationOverridden: Bool = false,
        gpsSource: GPSSource? = nil,
        inferredAnchorID: Int64? = nil,
        inferredAnchorPath: String? = nil,
        inferredAnchorCapturedLocal: String? = nil,
        inferredDeltaSec: Int? = nil,
        placeID: Int64? = nil,
        placeName: String? = nil,
        isFavorite: Bool = false,
        isHidden: Bool = false,
        storyText: String? = nil,
        storyEdited: Bool = false,
        transcriptText: String? = nil,
        ocrText: String? = nil,
        tags: [MediaTag] = []
    ) {
        self.id = id
        self.folderID = folderID
        self.path = path
        self.kind = kind
        self.size = size
        self.mtime = mtime
        self.cameraModel = cameraModel
        self.durationSec = durationSec
        self.capturedAt = capturedAt
        self.capturedLocal = capturedLocal
        self.lat = lat
        self.lon = lon
        self.manualLat = manualLat
        self.manualLon = manualLon
        self.locationOverridden = locationOverridden
        self.gpsSource = gpsSource
        self.inferredAnchorID = inferredAnchorID
        self.inferredAnchorPath = inferredAnchorPath
        self.inferredAnchorCapturedLocal = inferredAnchorCapturedLocal
        self.inferredDeltaSec = inferredDeltaSec
        self.placeID = placeID
        self.placeName = placeName
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.storyText = storyText
        self.storyEdited = storyEdited
        self.transcriptText = transcriptText
        self.ocrText = ocrText
        self.tags = tags
    }

    /// Active display coordinate: manual override when `locationOverridden` is true,
    /// otherwise the extracted/inferred `(lat, lon)`. Returns `nil` when cleared or unlocated.
    public var effectiveCoordinate: Coordinate? {
        if locationOverridden {
            guard let manualLat, let manualLon else { return nil }
            return Coordinate(latitude: manualLat, longitude: manualLon)
        }
        guard let lat, let lon else { return nil }
        return Coordinate(latitude: lat, longitude: lon)
    }
}
