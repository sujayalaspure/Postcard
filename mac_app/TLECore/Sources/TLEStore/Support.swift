import Foundation
import GRDB
import TLEModels

enum Geo {
    static let earthRadiusKm = 6371.0

    static func haversineKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let p1 = lat1 * .pi / 180, p2 = lat2 * .pi / 180
        let dp = p2 - p1
        let dl = (lon2 - lon1) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * earthRadiusKm * asin(min(1.0, a.squareRoot()))
    }
}

/// Errors thrown by `LibraryStore` write operations.
public enum LibraryStoreError: Error, Sendable, Equatable {
    case folderNotFound(String)
    case invalidArgument(String)
}

enum Timestamps {
    /// UTC "2025-05-03T13:53:49Z", used for folders.added_at / last_scan_at.
    static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }
}

/// Removes a trailing slash (except for "/") so folder prefixes compare consistently.
func normalizedFolderPath(_ path: String) -> String {
    var p = path
    while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
    return p
}

/// SQL fragment selecting a PlaceSummary (alias `p` for places).
let placeSummarySelect = """
    SELECT p.id, p.cluster_id, p.month, p.lat, p.lon, p.name, p.country, p.name_is_manual, p.media_count,
           (SELECT COUNT(*) FROM media m WHERE m.place_id = p.id AND m.kind = 'photo') AS photo_count,
           (SELECT COUNT(*) FROM media m WHERE m.place_id = p.id AND m.kind = 'video') AS video_count,
           p.first_captured, p.last_captured
    FROM places p
    """

func placeSummary(from row: Row) -> PlaceSummary {
    PlaceSummary(
        id: row["id"], clusterID: row["cluster_id"], month: row["month"],
        latitude: row["lat"], longitude: row["lon"], name: row["name"], country: row["country"],
        nameIsManual: (row["name_is_manual"] as Int64? ?? 0) != 0,
        mediaCount: row["media_count"], photoCount: row["photo_count"], videoCount: row["video_count"],
        firstCaptured: row["first_captured"], lastCaptured: row["last_captured"])
}

let mediaSummaryColumns = "m.path, m.kind, m.captured_at, m.lat, m.lon, m.date_source, m.gps_source, m.place_id, m.size"

func mediaSummary(from row: Row) -> MediaSummary {
    let kindRaw: String = row["kind"]
    let dateRaw: String? = row["date_source"]
    let gpsRaw: String? = row["gps_source"]
    return MediaSummary(
        path: row["path"], kind: MediaKind(rawValue: kindRaw) ?? .photo, capturedAt: row["captured_at"],
        latitude: row["lat"], longitude: row["lon"],
        dateSource: dateRaw.flatMap(DateSource.init(rawValue:)),
        gpsSource: gpsRaw.flatMap(GPSSource.init(rawValue:)),
        placeID: row["place_id"], size: row["size"])
}

/// Range bounds `[prefix + "/", prefix + "0")` matching every path strictly below a folder
/// ("0" is the character after "/"), usable with the unique index on media.path.
func pathRange(under folder: String) -> (lower: String, upper: String) {
    let f = normalizedFolderPath(folder)
    let base = f == "/" ? "" : f
    return (base + "/", base + "0")
}
