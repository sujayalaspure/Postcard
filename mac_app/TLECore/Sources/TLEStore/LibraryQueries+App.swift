// Queries used by the app UI. Unlike the LibraryQuerying (agent-facing) methods these are
// not capped, because the gallery needs every item of a place.

import Foundation
import GRDB
import TLEModels

extension LibraryQueries {
    /// Every media item assigned to a place, in capture order (undated last).
    public func media(inPlace placeID: Int64) throws -> [MediaSummary] {
        try readPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT \(mediaSummaryColumns) FROM media m
                WHERE m.place_id = ?
                ORDER BY m.captured_local IS NULL, m.captured_local, m.path
                """, arguments: [placeID]).map(mediaSummary(from:))
        }
    }

    /// All places, ordered by first capture (the route order).
    public func allPlaces() throws -> [PlaceSummary] {
        try readPool.read { db in
            try Row.fetchAll(db, sql: placeSummarySelect + " ORDER BY p.first_captured IS NULL, p.first_captured, p.id")
                .map(placeSummary(from:))
        }
    }
}

/// One located media item on the timeline: which place it belongs to and when it was taken.
public struct TimelinePoint: Sendable, Hashable {
    public var placeID: Int64
    public var capturedLocal: String    // "YYYY-MM-DDTHH:MM:SS"
    /// Absolute media path (manual trips pick their photos by folder).
    public var path: String

    public init(placeID: Int64, capturedLocal: String, path: String = "") {
        self.placeID = placeID
        self.capturedLocal = capturedLocal
        self.path = path
    }
}

extension LibraryQueries {
    /// Every dated media item that belongs to a place, in capture order. Used to rebuild the
    /// actual travel sequence (visits and trips) for drawing routes.
    public func visitTimeline() throws -> [TimelinePoint] {
        try readPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT place_id, captured_local, path FROM media
                WHERE place_id IS NOT NULL AND captured_local IS NOT NULL
                ORDER BY captured_local, path
                """).map { TimelinePoint(placeID: $0["place_id"], capturedLocal: $0["captured_local"], path: $0["path"]) }
        }
    }
}

extension LibraryQueries {
    /// (path, place id) for every located media item: used to build the folder search index.
    public func mediaPlacePaths() throws -> [(path: String, placeID: Int64)] {
        try readPool.read { db in
            try Row.fetchAll(db, sql: "SELECT path, place_id FROM media WHERE place_id IS NOT NULL")
                .map { (path: $0["path"] as String, placeID: $0["place_id"] as Int64) }
        }
    }
}
