// GPX and Google Timeline JSON parser + SQLite `imported_routes` persistence,
// plus fast read-only SQLite helpers for Postcard V2 Map, Drawer, and Place Pages.

import AppKit
import Foundation
import SQLite3
import TLEModels
import TLEStore
import UniformTypeIdentifiers

public enum RouteSourceFormat: String, Codable, Sendable, CaseIterable, Hashable {
    case gpx
    case googleTimeline = "google_timeline"

    public var displayName: String {
        switch self {
        case .gpx: "GPX"
        case .googleTimeline: "Google Timeline"
        }
    }
}

public struct ImportedRoutePoint: Codable, Sendable, Hashable {
    public var latitude: Double
    public var longitude: Double
    public var timestamp: String?
    public var elevation: Double?

    public init(latitude: Double, longitude: Double, timestamp: String? = nil, elevation: Double? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.timestamp = timestamp
        self.elevation = elevation
    }
}

public struct ParsedRoute: Sendable, Hashable {
    public var name: String
    public var sourceFormat: RouteSourceFormat
    public var startedAt: String?
    public var endedAt: String?
    public var points: [ImportedRoutePoint]

    public init(
        name: String,
        sourceFormat: RouteSourceFormat,
        startedAt: String?,
        endedAt: String?,
        points: [ImportedRoutePoint]
    ) {
        self.name = name
        self.sourceFormat = sourceFormat
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.points = points
    }
}

public struct ImportedRoute: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var name: String
    public var sourceFormat: RouteSourceFormat
    public var tripID: String?
    public var startedAt: String?
    public var endedAt: String?
    public var points: [ImportedRoutePoint]

    public init(
        id: Int64,
        name: String,
        sourceFormat: RouteSourceFormat,
        tripID: String? = nil,
        startedAt: String? = nil,
        endedAt: String? = nil,
        points: [ImportedRoutePoint]
    ) {
        self.id = id
        self.name = name
        self.sourceFormat = sourceFormat
        self.tripID = tripID
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.points = points
    }

    public var coordinates: [Coordinate] {
        points.map { Coordinate(latitude: $0.latitude, longitude: $0.longitude) }
    }

    public var distanceKm: Double {
        guard points.count > 1 else { return 0 }
        var total = 0.0
        for i in 1..<points.count {
            total += haversineKm(
                Coordinate(latitude: points[i - 1].latitude, longitude: points[i - 1].longitude),
                Coordinate(latitude: points[i].latitude, longitude: points[i].longitude)
            )
        }
        return total
    }
}

public enum RouteImportError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedFormat(String)
    case invalidGPX(String)
    case invalidJSON(String)
    case emptyRoute
    case databaseError(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return "Unsupported route file format (\(ext)). Choose a .gpx or Google Timeline .json file."
        case .invalidGPX(let detail):
            return "Could not parse GPX file: \(detail)"
        case .invalidJSON(let detail):
            return "Could not parse Google Timeline JSON: \(detail)"
        case .emptyRoute:
            return "The selected route file contains no valid GPS coordinates."
        case .databaseError(let message):
            return "Could not save imported route: \(message)"
        }
    }
}

public struct PlaceGPSBreakdown: Sendable, Hashable {
    public var totalCount: Int
    public var exactCount: Int
    public var inferredCount: Int
    public var photoCount: Int
    public var videoCount: Int

    public init(
        totalCount: Int = 0,
        exactCount: Int = 0,
        inferredCount: Int = 0,
        photoCount: Int = 0,
        videoCount: Int = 0
    ) {
        self.totalCount = totalCount
        self.exactCount = exactCount
        self.inferredCount = inferredCount
        self.photoCount = photoCount
        self.videoCount = videoCount
    }

    public var isAllInferred: Bool {
        totalCount > 0 && exactCount == 0 && inferredCount > 0
    }

    public var hasInferred: Bool {
        inferredCount > 0
    }
}

public struct MapZoneBounds: Equatable, Sendable, Hashable {
    public var minLat: Double
    public var maxLat: Double
    public var minLon: Double
    public var maxLon: Double

    public init(minLat: Double, maxLat: Double, minLon: Double, maxLon: Double) {
        self.minLat = min(minLat, maxLat)
        self.maxLat = max(minLat, maxLat)
        self.minLon = min(minLon, maxLon)
        self.maxLon = max(minLon, maxLon)
    }

    public func contains(latitude: Double, longitude: Double) -> Bool {
        latitude >= minLat && latitude <= maxLat && longitude >= minLon && longitude <= maxLon
    }
}

public struct MapMediaPoint: Sendable, Hashable, Identifiable {
    public var id: Int64
    public var path: String
    public var kind: MediaKind
    public var size: Int64
    public var capturedLocal: String?
    public var latitude: Double
    public var longitude: Double
    public var isInferred: Bool
    public var placeID: Int64?
    public var placeName: String?

    public init(
        id: Int64,
        path: String,
        kind: MediaKind,
        size: Int64,
        capturedLocal: String?,
        latitude: Double,
        longitude: Double,
        isInferred: Bool,
        placeID: Int64?,
        placeName: String?
    ) {
        self.id = id
        self.path = path
        self.kind = kind
        self.size = size
        self.capturedLocal = capturedLocal
        self.latitude = latitude
        self.longitude = longitude
        self.isInferred = isInferred
        self.placeID = placeID
        self.placeName = placeName
    }
}

/// Parses `.gpx` and Google Timeline `.json` tracks and persists them into SQLite `imported_routes`.
public struct RouteImportService: Sendable {
    public let databaseURL: URL

    private static let jsonEncoder = JSONEncoder()
    private static let jsonDecoder = JSONDecoder()

    public init(store: LibraryStore) {
        self.databaseURL = store.url
    }

    public init(databaseURL: URL) {
        self.databaseURL = databaseURL
    }

    // MARK: - Import & Persistence

    @discardableResult
    public func importFile(at url: URL, name: String? = nil, tripID: String? = nil) throws -> ImportedRoute {
        let data = try Data(contentsOf: url)
        let baseName = url.deletingPathExtension().lastPathComponent
        let preferredName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return try importData(
            data,
            fileName: url.lastPathComponent,
            format: nil,
            name: (preferredName?.isEmpty == false) ? preferredName : baseName,
            tripID: tripID
        )
    }

    @discardableResult
    public func importData(
        _ data: Data,
        fileName: String,
        format: RouteSourceFormat? = nil,
        name: String? = nil,
        tripID: String? = nil
    ) throws -> ImportedRoute {
        let defaultName = (name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? name!.trimmingCharacters(in: .whitespacesAndNewlines)
            : URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        let parsed = try Self.parse(data: data, fileName: fileName, format: format, name: defaultName)
        return try saveRoute(
            name: parsed.name,
            sourceFormat: parsed.sourceFormat,
            tripID: tripID,
            startedAt: parsed.startedAt,
            endedAt: parsed.endedAt,
            points: parsed.points
        )
    }

    @discardableResult
    public func saveRoute(
        name: String,
        sourceFormat: RouteSourceFormat,
        tripID: String? = nil,
        startedAt: String? = nil,
        endedAt: String? = nil,
        points: [ImportedRoutePoint]
    ) throws -> ImportedRoute {
        guard !points.isEmpty else { throw RouteImportError.emptyRoute }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleanName.isEmpty ? sourceFormat.displayName : cleanName
        let pointsData = try Self.jsonEncoder.encode(points)
        let pointsJSON = String(decoding: pointsData, as: UTF8.self)

        return try withDatabase(readonly: false) { db in
            let sql = """
                INSERT INTO imported_routes (name, source_format, trip_id, started_at, ended_at, points_json)
                VALUES (?, ?, ?, ?, ?, ?)
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
            defer { sqlite3_finalize(stmt) }

            Self.bindText(finalName, at: 1, in: stmt)
            Self.bindText(sourceFormat.rawValue, at: 2, in: stmt)
            Self.bindOptionalText(tripID, at: 3, in: stmt)
            Self.bindOptionalText(startedAt, at: 4, in: stmt)
            Self.bindOptionalText(endedAt, at: 5, in: stmt)
            Self.bindText(pointsJSON, at: 6, in: stmt)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
            let rowID = sqlite3_last_insert_rowid(db)
            return ImportedRoute(
                id: rowID,
                name: finalName,
                sourceFormat: sourceFormat,
                tripID: tripID,
                startedAt: startedAt,
                endedAt: endedAt,
                points: points
            )
        }
    }

    public func fetchAllRoutes() throws -> [ImportedRoute] {
        try fetchRoutes(matchingTripID: nil)
    }

    public func fetchRoutes(tripID: String) throws -> [ImportedRoute] {
        try fetchRoutes(matchingTripID: tripID)
    }

    private func fetchRoutes(matchingTripID tripID: String?) throws -> [ImportedRoute] {
        try withDatabase(readonly: true) { db in
            let sql: String
            if tripID != nil {
                sql = """
                    SELECT id, name, source_format, trip_id, started_at, ended_at, points_json
                    FROM imported_routes
                    WHERE trip_id = ?
                    ORDER BY started_at IS NULL ASC, started_at ASC, id DESC
                    """
            } else {
                sql = """
                    SELECT id, name, source_format, trip_id, started_at, ended_at, points_json
                    FROM imported_routes
                    ORDER BY started_at IS NULL ASC, started_at ASC, id DESC
                    """
            }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
            defer { sqlite3_finalize(stmt) }

            if let tripID {
                Self.bindText(tripID, at: 1, in: stmt)
            }

            var routes: [ImportedRoute] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = sqlite3_column_int64(stmt, 0)
                let name = Self.columnText(stmt, at: 1) ?? "Imported route"
                let formatRaw = Self.columnText(stmt, at: 2) ?? RouteSourceFormat.gpx.rawValue
                let format = RouteSourceFormat(rawValue: formatRaw) ?? .gpx
                let rowTripID = Self.columnText(stmt, at: 3)
                let startedAt = Self.columnText(stmt, at: 4)
                let endedAt = Self.columnText(stmt, at: 5)
                let pointsJSON = Self.columnText(stmt, at: 6) ?? "[]"
                let points = (try? Self.jsonDecoder.decode([ImportedRoutePoint].self, from: Data(pointsJSON.utf8))) ?? []
                routes.append(ImportedRoute(
                    id: id,
                    name: name,
                    sourceFormat: format,
                    tripID: rowTripID,
                    startedAt: startedAt,
                    endedAt: endedAt,
                    points: points
                ))
            }
            return routes
        }
    }

    public func assignRoute(id: Int64, toTripID tripID: String?) throws {
        try withDatabase(readonly: false) { db in
            let sql = "UPDATE imported_routes SET trip_id = ? WHERE id = ?"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
            defer { sqlite3_finalize(stmt) }
            Self.bindOptionalText(tripID, at: 1, in: stmt)
            sqlite3_bind_int64(stmt, 2, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
        }
    }

    public func deleteRoute(id: Int64) throws {
        try withDatabase(readonly: false) { db in
            let sql = "DELETE FROM imported_routes WHERE id = ?"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
        }
    }

    // MARK: - Parsing

    public static func parse(
        data: Data,
        fileName: String = "route",
        format: RouteSourceFormat? = nil,
        name: String? = nil
    ) throws -> ParsedRoute {
        let fallbackName = (name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? name!.trimmingCharacters(in: .whitespacesAndNewlines)
            : URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        let resolvedName = fallbackName.isEmpty ? "Imported Route" : fallbackName

        let detectedFormat: RouteSourceFormat
        if let format {
            detectedFormat = format
        } else {
            let ext = (fileName as NSString).pathExtension.lowercased()
            if ext == "gpx" {
                detectedFormat = .gpx
            } else if ext == "json" {
                detectedFormat = .googleTimeline
            } else {
                let prefix = String(decoding: data.prefix(256), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if prefix.hasPrefix("<") {
                    detectedFormat = .gpx
                } else if prefix.hasPrefix("{") || prefix.hasPrefix("[") {
                    detectedFormat = .googleTimeline
                } else {
                    throw RouteImportError.unsupportedFormat(ext.isEmpty ? "unknown" : ".\(ext)")
                }
            }
        }

        switch detectedFormat {
        case .gpx:
            return try parseGPX(data: data, defaultName: resolvedName)
        case .googleTimeline:
            return try parseGoogleTimeline(data: data, defaultName: resolvedName)
        }
    }

    public static func parseGPX(data: Data, defaultName: String = "GPX Track") throws -> ParsedRoute {
        let delegate = GPXParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            if let error = parser.parserError {
                throw RouteImportError.invalidGPX(error.localizedDescription)
            }
            throw RouteImportError.invalidGPX("Malformed XML")
        }

        let chosenPoints: [ImportedRoutePoint]
        if !delegate.trackPoints.isEmpty {
            chosenPoints = delegate.trackPoints
        } else if !delegate.routePoints.isEmpty {
            chosenPoints = delegate.routePoints
        } else {
            chosenPoints = delegate.waypointPoints
        }

        let deduped = deduplicateConsecutive(chosenPoints)
        guard !deduped.isEmpty else {
            throw RouteImportError.emptyRoute
        }

        let name = delegate.preferredName ?? defaultName
        let timestamps = deduped.compactMap(\.timestamp).filter { !$0.isEmpty }
        return ParsedRoute(
            name: name,
            sourceFormat: .gpx,
            startedAt: timestamps.first,
            endedAt: timestamps.last,
            points: deduped
        )
    }

    public static func parseGoogleTimeline(data: Data, defaultName: String = "Google Timeline") throws -> ParsedRoute {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw RouteImportError.invalidJSON(error.localizedDescription)
        }

        var points: [ImportedRoutePoint] = []
        var extractedName: String?

        if let dict = jsonObject as? [String: Any] {
            if let rawName = dict["name"] as? String {
                let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { extractedName = trimmed }
            }

            if let segments = dict["semanticSegments"] as? [[String: Any]] {
                for segment in segments {
                    collectSemanticSegment(segment, into: &points)
                }
            }

            if let objects = dict["timelineObjects"] as? [[String: Any]] {
                for obj in objects {
                    collectTimelineObject(obj, into: &points)
                }
            }

            if let rawLocations = dict["locations"] as? [[String: Any]] {
                for loc in rawLocations {
                    if let pt = parseLocationRecord(loc) {
                        points.append(pt)
                    }
                }
            }
        } else if let array = jsonObject as? [[String: Any]] {
            for item in array {
                if item["timelinePath"] != nil || item["visit"] != nil || item["activity"] != nil {
                    collectSemanticSegment(item, into: &points)
                } else if item["activitySegment"] != nil || item["placeVisit"] != nil {
                    collectTimelineObject(item, into: &points)
                } else if let pt = parseLocationRecord(item) {
                    points.append(pt)
                }
            }
        } else {
            throw RouteImportError.invalidJSON("Expected JSON object or array at root")
        }

        let deduped = deduplicateConsecutive(points)
        guard !deduped.isEmpty else {
            throw RouteImportError.emptyRoute
        }

        let timestamps = deduped.compactMap(\.timestamp).filter { !$0.isEmpty }
        return ParsedRoute(
            name: extractedName ?? defaultName,
            sourceFormat: .googleTimeline,
            startedAt: timestamps.first,
            endedAt: timestamps.last,
            points: deduped
        )
    }

    private static func collectSemanticSegment(_ segment: [String: Any], into points: inout [ImportedRoutePoint]) {
        let segStart = segment["startTime"] as? String
        let segEnd = segment["endTime"] as? String

        if let path = segment["timelinePath"] as? [[String: Any]], !path.isEmpty {
            var pathPoints: [ImportedRoutePoint] = []
            for entry in path {
                if let rawPoint = entry["point"] as? String,
                   let coord = parseLatLngString(rawPoint) {
                    let time = (entry["time"] as? String) ?? segStart
                    pathPoints.append(ImportedRoutePoint(latitude: coord.latitude, longitude: coord.longitude, timestamp: time))
                } else if let pt = parseLocationRecord(entry, fallbackTimestamp: segStart) {
                    pathPoints.append(pt)
                }
            }
            if !pathPoints.isEmpty {
                points.append(contentsOf: pathPoints)
                return
            }
        }

        if let activity = segment["activity"] as? [String: Any] {
            if let start = activity["start"] as? [String: Any],
               let coord = parseAnyCoordinate(in: start) {
                points.append(ImportedRoutePoint(latitude: coord.latitude, longitude: coord.longitude, timestamp: segStart))
            }
            if let end = activity["end"] as? [String: Any],
               let coord = parseAnyCoordinate(in: end) {
                points.append(ImportedRoutePoint(latitude: coord.latitude, longitude: coord.longitude, timestamp: segEnd ?? segStart))
            }
        }

        if let visit = segment["visit"] as? [String: Any],
           let candidate = visit["topCandidate"] as? [String: Any],
           let placeLoc = candidate["placeLocation"] as? [String: Any],
           let coord = parseAnyCoordinate(in: placeLoc) {
            points.append(ImportedRoutePoint(latitude: coord.latitude, longitude: coord.longitude, timestamp: segStart))
        }
    }

    private static func collectTimelineObject(_ obj: [String: Any], into points: inout [ImportedRoutePoint]) {
        if let activity = obj["activitySegment"] as? [String: Any] {
            let duration = activity["duration"] as? [String: Any]
            let startTime = duration?["startTimestamp"] as? String ?? duration?["startTimestampMs"].flatMap(msTimestampToISO)
            let endTime = duration?["endTimestamp"] as? String ?? duration?["endTimestampMs"].flatMap(msTimestampToISO)

            if let rawPath = activity["simplifiedRawPath"] as? [String: Any],
               let rawPoints = rawPath["points"] as? [[String: Any]], !rawPoints.isEmpty {
                for entry in rawPoints {
                    if let pt = parseLocationRecord(entry, fallbackTimestamp: startTime) {
                        points.append(pt)
                    }
                }
                return
            }

            if let startLoc = activity["startLocation"] as? [String: Any],
               let coord = parseAnyCoordinate(in: startLoc) {
                points.append(ImportedRoutePoint(latitude: coord.latitude, longitude: coord.longitude, timestamp: startTime))
            }

            if let waypointPath = activity["waypointPath"] as? [String: Any],
               let waypoints = waypointPath["waypoints"] as? [[String: Any]] {
                for wp in waypoints {
                    if let coord = parseAnyCoordinate(in: wp) {
                        points.append(ImportedRoutePoint(latitude: coord.latitude, longitude: coord.longitude, timestamp: startTime))
                    }
                }
            }

            if let endLoc = activity["endLocation"] as? [String: Any],
               let coord = parseAnyCoordinate(in: endLoc) {
                points.append(ImportedRoutePoint(latitude: coord.latitude, longitude: coord.longitude, timestamp: endTime ?? startTime))
            }
        }

        if let visit = obj["placeVisit"] as? [String: Any],
           let location = visit["location"] as? [String: Any],
           let coord = parseAnyCoordinate(in: location) {
            let duration = visit["duration"] as? [String: Any]
            let startTime = duration?["startTimestamp"] as? String ?? duration?["startTimestampMs"].flatMap(msTimestampToISO)
            points.append(ImportedRoutePoint(latitude: coord.latitude, longitude: coord.longitude, timestamp: startTime))
        }
    }

    private static func parseLocationRecord(_ dict: [String: Any], fallbackTimestamp: String? = nil) -> ImportedRoutePoint? {
        guard let coord = parseAnyCoordinate(in: dict) else { return nil }
        let ts = (dict["timestamp"] as? String)
            ?? (dict["time"] as? String)
            ?? dict["timestampMs"].flatMap(msTimestampToISO)
            ?? fallbackTimestamp
        let alt = (dict["altitude"] as? NSNumber)?.doubleValue
        return ImportedRoutePoint(latitude: coord.latitude, longitude: coord.longitude, timestamp: ts, elevation: alt)
    }

    private static func parseAnyCoordinate(in dict: [String: Any]) -> Coordinate? {
        if let latE7 = (dict["latitudeE7"] as? NSNumber)?.doubleValue ?? (dict["latE7"] as? NSNumber)?.doubleValue,
           let lonE7 = (dict["longitudeE7"] as? NSNumber)?.doubleValue ?? (dict["lngE7"] as? NSNumber)?.doubleValue ?? (dict["lonE7"] as? NSNumber)?.doubleValue {
            return validatedCoordinate(lat: latE7 / 10_000_000.0, lon: lonE7 / 10_000_000.0)
        }
        if let lat = (dict["latitude"] as? NSNumber)?.doubleValue ?? (dict["lat"] as? NSNumber)?.doubleValue,
           let lon = (dict["longitude"] as? NSNumber)?.doubleValue ?? (dict["lng"] as? NSNumber)?.doubleValue ?? (dict["lon"] as? NSNumber)?.doubleValue {
            return validatedCoordinate(lat: lat, lon: lon)
        }
        if let latLng = (dict["latLng"] as? String) ?? (dict["point"] as? String) {
            return parseLatLngString(latLng)
        }
        return nil
    }

    public static func parseLatLngString(_ raw: String) -> Coordinate? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("geo:") {
            cleaned = String(cleaned.dropFirst(4))
        }
        cleaned = cleaned.replacingOccurrences(of: "°", with: "")
        let parts = cleaned.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count >= 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else {
            return nil
        }
        return validatedCoordinate(lat: lat, lon: lon)
    }

    private static func validatedCoordinate(lat: Double, lon: Double) -> Coordinate? {
        guard lat.isFinite, lon.isFinite,
              (-90.0...90.0).contains(lat),
              (-180.0...180.0).contains(lon),
              !(lat == 0 && lon == 0) else {
            return nil
        }
        return Coordinate(latitude: lat, longitude: lon)
    }

    private static func msTimestampToISO(_ value: Any) -> String? {
        let ms: Double?
        if let str = value as? String {
            ms = Double(str)
        } else if let num = value as? NSNumber {
            ms = num.doubleValue
        } else {
            ms = nil
        }
        guard let ms, ms.isFinite else { return nil }
        let date = Date(timeIntervalSince1970: ms / 1000.0)
        return isoDateString(date)
    }

    private static func isoDateString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    private static func deduplicateConsecutive(_ points: [ImportedRoutePoint]) -> [ImportedRoutePoint] {
        var out: [ImportedRoutePoint] = []
        out.reserveCapacity(points.count)
        for pt in points {
            if let last = out.last,
               abs(last.latitude - pt.latitude) < 1e-6,
               abs(last.longitude - pt.longitude) < 1e-6 {
                continue
            }
            out.append(pt)
        }
        return out
    }

    // MARK: - Map, Drawer, & Cross-Year Place Page Queries

    public func fetchPlaceGPSMap(
        filter: PlaceFilter,
        kind: MediaKindFilter = .all,
        includeHidden: Bool = false
    ) throws -> [Int64: PlaceGPSBreakdown] {
        try withDatabase(readonly: true) { db in
            var clauses = ["m.place_id IS NOT NULL"]
            var args: [String] = []
            if !includeHidden { clauses.append("m.is_hidden = 0") }
            if let mediaKind = kind.mediaKind {
                clauses.append("m.kind = ?")
                args.append(mediaKind.rawValue)
            }
            if !filter.years.isEmpty {
                let ys = filter.years.sorted().map { String(format: "%04d", $0) }
                let marks = Array(repeating: "?", count: ys.count).joined(separator: ",")
                clauses.append("m.captured_local IS NOT NULL AND substr(m.captured_local, 1, 4) IN (\(marks))")
                args.append(contentsOf: ys)
            }
            if !filter.months.isEmpty {
                let ms = filter.months.sorted().map { String(format: "%02d", $0) }
                let marks = Array(repeating: "?", count: ms.count).joined(separator: ",")
                clauses.append("m.captured_local IS NOT NULL AND substr(m.captured_local, 6, 2) IN (\(marks))")
                args.append(contentsOf: ms)
            }
            let sql = """
                SELECT m.place_id,
                       COUNT(*) AS total,
                       SUM(CASE WHEN (m.location_overridden = 1 AND m.manual_lat IS NOT NULL AND m.manual_lon IS NOT NULL)
                                  OR (m.location_overridden = 0 AND m.lat IS NOT NULL AND m.lon IS NOT NULL AND (m.gps_source IS NULL OR m.gps_source != 'inferred'))
                                THEN 1 ELSE 0 END) AS exact_cnt,
                       SUM(CASE WHEN m.location_overridden = 0 AND m.gps_source = 'inferred' AND m.lat IS NOT NULL AND m.lon IS NOT NULL
                                THEN 1 ELSE 0 END) AS inferred_cnt,
                       SUM(CASE WHEN m.kind = 'photo' THEN 1 ELSE 0 END) AS photo_cnt,
                       SUM(CASE WHEN m.kind = 'video' THEN 1 ELSE 0 END) AS video_cnt
                FROM media m
                WHERE \(clauses.joined(separator: " AND "))
                GROUP BY m.place_id
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
            defer { sqlite3_finalize(stmt) }
            for (idx, arg) in args.enumerated() {
                Self.bindText(arg, at: Int32(idx + 1), in: stmt)
            }

            var map: [Int64: PlaceGPSBreakdown] = [:]
            while sqlite3_step(stmt) == SQLITE_ROW {
                let placeID = sqlite3_column_int64(stmt, 0)
                map[placeID] = PlaceGPSBreakdown(
                    totalCount: Int(sqlite3_column_int64(stmt, 1)),
                    exactCount: Int(sqlite3_column_int64(stmt, 2)),
                    inferredCount: Int(sqlite3_column_int64(stmt, 3)),
                    photoCount: Int(sqlite3_column_int64(stmt, 4)),
                    videoCount: Int(sqlite3_column_int64(stmt, 5))
                )
            }
            return map
        }
    }

    public func fetchDrawerStats(placeIDs: [Int64], filter: MediaGridFilter) throws -> PlaceGPSBreakdown {
        guard !placeIDs.isEmpty else { return PlaceGPSBreakdown() }
        return try withDatabase(readonly: true) { db in
            let (clauses, textArgs, intArgs) = Self.mediaWhereClauses(placeIDs: placeIDs, filter: filter)
            let sql = """
                SELECT COUNT(*) AS total,
                       COALESCE(SUM(CASE WHEN (m.location_overridden = 1 AND m.manual_lat IS NOT NULL AND m.manual_lon IS NOT NULL)
                                           OR (m.location_overridden = 0 AND m.lat IS NOT NULL AND m.lon IS NOT NULL AND (m.gps_source IS NULL OR m.gps_source != 'inferred'))
                                         THEN 1 ELSE 0 END), 0) AS exact_cnt,
                       COALESCE(SUM(CASE WHEN m.location_overridden = 0 AND m.gps_source = 'inferred' AND m.lat IS NOT NULL AND m.lon IS NOT NULL
                                         THEN 1 ELSE 0 END), 0) AS inferred_cnt,
                       COALESCE(SUM(CASE WHEN m.kind = 'photo' THEN 1 ELSE 0 END), 0) AS photo_cnt,
                       COALESCE(SUM(CASE WHEN m.kind = 'video' THEN 1 ELSE 0 END), 0) AS video_cnt
                FROM media m
                WHERE \(clauses.joined(separator: " AND "))
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
            defer { sqlite3_finalize(stmt) }
            Self.bindWhereArgs(textArgs: textArgs, intArgs: intArgs, in: stmt)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return PlaceGPSBreakdown() }
            return PlaceGPSBreakdown(
                totalCount: Int(sqlite3_column_int64(stmt, 0)),
                exactCount: Int(sqlite3_column_int64(stmt, 1)),
                inferredCount: Int(sqlite3_column_int64(stmt, 2)),
                photoCount: Int(sqlite3_column_int64(stmt, 3)),
                videoCount: Int(sqlite3_column_int64(stmt, 4))
            )
        }
    }

    public func fetchDrawerPaths(placeIDs: [Int64], filter: MediaGridFilter) throws -> [String] {
        guard !placeIDs.isEmpty else { return [] }
        return try withDatabase(readonly: true) { db in
            let (clauses, textArgs, intArgs) = Self.mediaWhereClauses(placeIDs: placeIDs, filter: filter)
            let sql = """
                SELECT m.path
                FROM media m
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY m.captured_local IS NULL ASC, m.captured_local DESC, m.id DESC
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
            defer { sqlite3_finalize(stmt) }
            Self.bindWhereArgs(textArgs: textArgs, intArgs: intArgs, in: stmt)
            var paths: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let p = Self.columnText(stmt, at: 0) {
                    paths.append(p)
                }
            }
            return paths
        }
    }

    public func fetchMediaMarkersInBounds(
        bounds: MapZoneBounds,
        filter: MediaGridFilter,
        limit: Int = 120
    ) throws -> [MapMediaPoint] {
        let clampedLimit = max(1, min(limit, 300))
        return try withDatabase(readonly: true) { db in
            var (clauses, textArgs, intArgs) = Self.mediaWhereClauses(placeIDs: nil, filter: filter)
            clauses.append("""
                ((m.location_overridden = 1 AND m.manual_lat BETWEEN ? AND ? AND m.manual_lon BETWEEN ? AND ?)
                 OR (m.location_overridden = 0 AND m.lat BETWEEN ? AND ? AND m.lon BETWEEN ? AND ?))
                """)
            let sql = """
                SELECT m.id, m.path, m.kind, m.size, m.captured_local,
                       CASE WHEN m.location_overridden = 1 THEN m.manual_lat ELSE m.lat END AS eff_lat,
                       CASE WHEN m.location_overridden = 1 THEN m.manual_lon ELSE m.lon END AS eff_lon,
                       m.gps_source, m.location_overridden, m.place_id, p.name
                FROM media m
                LEFT JOIN places p ON p.id = m.place_id
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY m.is_favorite DESC, m.captured_local DESC, m.id DESC
                LIMIT ?
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
            defer { sqlite3_finalize(stmt) }

            var idx = Self.bindWhereArgs(textArgs: textArgs, intArgs: intArgs, in: stmt)
            let doubles = [
                bounds.minLat, bounds.maxLat, bounds.minLon, bounds.maxLon,
                bounds.minLat, bounds.maxLat, bounds.minLon, bounds.maxLon
            ]
            for d in doubles {
                sqlite3_bind_double(stmt, idx, d)
                idx += 1
            }
            sqlite3_bind_int64(stmt, idx, Int64(clampedLimit))

            var result: [MapMediaPoint] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard sqlite3_column_type(stmt, 5) != SQLITE_NULL,
                      sqlite3_column_type(stmt, 6) != SQLITE_NULL else { continue }
                let id = sqlite3_column_int64(stmt, 0)
                let path = Self.columnText(stmt, at: 1) ?? ""
                let kind = MediaKind(rawValue: Self.columnText(stmt, at: 2) ?? "photo") ?? .photo
                let size = sqlite3_column_int64(stmt, 3)
                let capturedLocal = Self.columnText(stmt, at: 4)
                let lat = sqlite3_column_double(stmt, 5)
                let lon = sqlite3_column_double(stmt, 6)
                let gpsSource = Self.columnText(stmt, at: 7)
                let overridden = sqlite3_column_int64(stmt, 8) != 0
                let placeID: Int64? = sqlite3_column_type(stmt, 9) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 9)
                let placeName = Self.columnText(stmt, at: 10)
                result.append(MapMediaPoint(
                    id: id,
                    path: path,
                    kind: kind,
                    size: size,
                    capturedLocal: capturedLocal,
                    latitude: lat,
                    longitude: lon,
                    isInferred: !overridden && gpsSource == GPSSource.inferred.rawValue,
                    placeID: placeID,
                    placeName: placeName
                ))
            }
            return result
        }
    }

    public func fetchPlaceIDsInZone(bounds: MapZoneBounds, filter: MediaGridFilter) throws -> [Int64] {
        try withDatabase(readonly: true) { db in
            var (clauses, textArgs, intArgs) = Self.mediaWhereClauses(placeIDs: nil, filter: filter)
            clauses.append("m.place_id IS NOT NULL")
            clauses.append("""
                ((m.location_overridden = 1 AND m.manual_lat BETWEEN ? AND ? AND m.manual_lon BETWEEN ? AND ?)
                 OR (m.location_overridden = 0 AND m.lat BETWEEN ? AND ? AND m.lon BETWEEN ? AND ?))
                """)
            let sql = """
                SELECT DISTINCT m.place_id
                FROM media m
                WHERE \(clauses.joined(separator: " AND "))
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
            defer { sqlite3_finalize(stmt) }
            var idx = Self.bindWhereArgs(textArgs: textArgs, intArgs: intArgs, in: stmt)
            let doubles = [
                bounds.minLat, bounds.maxLat, bounds.minLon, bounds.maxLon,
                bounds.minLat, bounds.maxLat, bounds.minLon, bounds.maxLon
            ]
            for d in doubles {
                sqlite3_bind_double(stmt, idx, d)
                idx += 1
            }
            var ids: [Int64] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                ids.append(sqlite3_column_int64(stmt, 0))
            }
            return ids
        }
    }

    public func fetchCrossYearMedia(
        placeIDs: [Int64],
        kind: MediaKindFilter = .all,
        includeInferred: Bool = true,
        limit: Int = 2000
    ) throws -> [MediaGridRow] {
        guard !placeIDs.isEmpty else { return [] }
        let filter = MediaGridFilter(
            kind: kind,
            includeHidden: false,
            gpsFilter: includeInferred ? .all : .realOnly
        )
        return try withDatabase(readonly: true) { db in
            let (clauses, textArgs, intArgs) = Self.mediaWhereClauses(placeIDs: placeIDs, filter: filter)
            let sql = """
                SELECT m.id, m.path, m.kind, m.size, m.mtime, m.captured_local, m.duration_sec,
                       m.gps_source, m.location_overridden, m.is_favorite, m.is_hidden,
                       m.place_id, p.name
                FROM media m
                LEFT JOIN places p ON p.id = m.place_id
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY m.captured_local IS NULL ASC, m.captured_local DESC, m.id DESC
                LIMIT ?
                """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw RouteImportError.databaseError(Self.lastError(db))
            }
            defer { sqlite3_finalize(stmt) }
            let idx = Self.bindWhereArgs(textArgs: textArgs, intArgs: intArgs, in: stmt)
            sqlite3_bind_int64(stmt, idx, Int64(max(1, limit)))

            var rows: [MediaGridRow] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = sqlite3_column_int64(stmt, 0)
                let path = Self.columnText(stmt, at: 1) ?? ""
                let kindVal = MediaKind(rawValue: Self.columnText(stmt, at: 2) ?? "photo") ?? .photo
                let size = sqlite3_column_int64(stmt, 3)
                let mtime = sqlite3_column_double(stmt, 4)
                let captured = Self.columnText(stmt, at: 5)
                let duration: Double? = sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 6)
                let gpsSource = Self.columnText(stmt, at: 7).flatMap(GPSSource.init(rawValue:))
                let overridden = sqlite3_column_int64(stmt, 8) != 0
                let isFavorite = sqlite3_column_int64(stmt, 9) != 0
                let isHidden = sqlite3_column_int64(stmt, 10) != 0
                let placeID: Int64? = sqlite3_column_type(stmt, 11) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 11)
                let placeName = Self.columnText(stmt, at: 12)
                rows.append(MediaGridRow(
                    id: id,
                    path: path,
                    kind: kindVal,
                    size: size,
                    mtime: mtime,
                    capturedLocal: captured,
                    durationSec: duration,
                    gpsSource: gpsSource,
                    locationOverridden: overridden,
                    isFavorite: isFavorite,
                    isHidden: isHidden,
                    placeID: placeID,
                    placeName: placeName
                ))
            }
            return rows
        }
    }

    // MARK: - SQLite Helpers

    private static func mediaWhereClauses(
        placeIDs: [Int64]?,
        filter: MediaGridFilter
    ) -> (clauses: [String], textArgs: [String], intArgs: [Int64]) {
        var clauses: [String] = []
        var textArgs: [String] = []
        var intArgs: [Int64] = []

        if !filter.includeHidden {
            clauses.append("m.is_hidden = 0")
        }
        if let mediaKind = filter.kind.mediaKind {
            clauses.append("m.kind = ?")
            textArgs.append(mediaKind.rawValue)
        }
        switch filter.gpsFilter {
        case .all:
            break
        case .realOnly:
            clauses.append("""
                ((m.location_overridden = 1 AND m.manual_lat IS NOT NULL AND m.manual_lon IS NOT NULL)
                 OR (m.location_overridden = 0 AND m.lat IS NOT NULL AND m.lon IS NOT NULL AND (m.gps_source IS NULL OR m.gps_source != 'inferred')))
                """)
        case .withInferred:
            clauses.append("""
                ((m.location_overridden = 1 AND m.manual_lat IS NOT NULL AND m.manual_lon IS NOT NULL)
                 OR (m.location_overridden = 0 AND m.lat IS NOT NULL AND m.lon IS NOT NULL))
                """)
        }
        if !filter.years.isEmpty {
            let ys = filter.years.sorted().map { String(format: "%04d", $0) }
            let marks = Array(repeating: "?", count: ys.count).joined(separator: ",")
            clauses.append("m.captured_local IS NOT NULL AND substr(m.captured_local, 1, 4) IN (\(marks))")
            textArgs.append(contentsOf: ys)
        }
        if !filter.months.isEmpty {
            let ms = filter.months.sorted().map { String(format: "%02d", $0) }
            let marks = Array(repeating: "?", count: ms.count).joined(separator: ",")
            clauses.append("m.captured_local IS NOT NULL AND substr(m.captured_local, 6, 2) IN (\(marks))")
            textArgs.append(contentsOf: ms)
        }
        if let placeIDs, !placeIDs.isEmpty {
            let marks = Array(repeating: "?", count: placeIDs.count).joined(separator: ",")
            clauses.append("m.place_id IN (\(marks))")
            intArgs.append(contentsOf: placeIDs)
        }
        if clauses.isEmpty {
            clauses.append("1 = 1")
        }
        return (clauses, textArgs, intArgs)
    }

    @discardableResult
    private static func bindWhereArgs(textArgs: [String], intArgs: [Int64], in stmt: OpaquePointer) -> Int32 {
        var idx: Int32 = 1
        for text in textArgs {
            bindText(text, at: idx, in: stmt)
            idx += 1
        }
        for value in intArgs {
            sqlite3_bind_int64(stmt, idx, value)
            idx += 1
        }
        return idx
    }

    private func withDatabase<T>(readonly: Bool, _ body: (OpaquePointer) throws -> T) throws -> T {
        var db: OpaquePointer?
        let flags = readonly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        let rc = sqlite3_open_v2(databaseURL.path, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed (\(rc))"
            if let db { sqlite3_close(db) }
            throw RouteImportError.databaseError(msg)
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 10_000)
        return try body(db)
    }

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func bindText(_ value: String, at index: Int32, in stmt: OpaquePointer) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }

    private static func bindOptionalText(_ value: String?, at index: Int32, in stmt: OpaquePointer) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private static func columnText(_ stmt: OpaquePointer, at index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }

    private static func lastError(_ db: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(db))
    }
}

// MARK: - GPX XMLParser Delegate

private final class GPXParserDelegate: NSObject, XMLParserDelegate {
    var trackPoints: [ImportedRoutePoint] = []
    var routePoints: [ImportedRoutePoint] = []
    var waypointPoints: [ImportedRoutePoint] = []
    var preferredName: String?

    private enum PointKind { case track, route, waypoint }
    private var elementStack: [String] = []
    private var activePointKind: PointKind?
    private var currentLat: Double?
    private var currentLon: Double?
    private var currentEle: Double?
    private var currentTime: String?
    private var textBuffer = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        let tag = localName(elementName)
        elementStack.append(tag)
        textBuffer = ""

        switch tag {
        case "trkpt", "rtept", "wpt":
            let kind: PointKind = (tag == "trkpt") ? .track : (tag == "rtept" ? .route : .waypoint)
            activePointKind = kind
            currentLat = attributeDict["lat"].flatMap(Double.init)
            currentLon = attributeDict["lon"].flatMap(Double.init)
            currentEle = nil
            currentTime = nil
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let tag = localName(elementName)
        let trimmed = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

        switch tag {
        case "trkpt", "rtept", "wpt":
            if let lat = currentLat, let lon = currentLon,
               lat.isFinite, lon.isFinite,
               (-90.0...90.0).contains(lat),
               (-180.0...180.0).contains(lon),
               let kind = activePointKind {
                let point = ImportedRoutePoint(
                    latitude: lat,
                    longitude: lon,
                    timestamp: currentTime?.isEmpty == false ? currentTime : nil,
                    elevation: currentEle
                )
                switch kind {
                case .track: trackPoints.append(point)
                case .route: routePoints.append(point)
                case .waypoint: waypointPoints.append(point)
                }
            }
            activePointKind = nil
            currentLat = nil
            currentLon = nil
            currentEle = nil
            currentTime = nil
        case "ele":
            if activePointKind != nil, let ele = Double(trimmed), ele.isFinite {
                currentEle = ele
            }
        case "time":
            if activePointKind != nil, !trimmed.isEmpty {
                currentTime = trimmed
            }
        case "name":
            let parent = elementStack.dropLast().last
            if (parent == "trk" || parent == "rte" || parent == "metadata"), !trimmed.isEmpty {
                if preferredName == nil || parent == "trk" || parent == "rte" {
                    preferredName = trimmed
                }
            }
        default:
            break
        }

        if !elementStack.isEmpty {
            elementStack.removeLast()
        }
        textBuffer = ""
    }

    private func localName(_ elementName: String) -> String {
        if let colon = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...]).lowercased()
        }
        return elementName.lowercased()
    }
}

// MARK: - AppModel Helpers

extension AppModel {
    public func loadImportedRoutes() async -> [ImportedRoute] {
        guard let store else { return [] }
        let service = RouteImportService(store: store)
        return await Task.detached(priority: .userInitiated) {
            (try? service.fetchAllRoutes()) ?? []
        }.value
    }

    public func importRoute(from url: URL, tripID: String? = nil) async -> Result<ImportedRoute, Error> {
        guard let store else {
            return .failure(RouteImportError.databaseError("Library store is not open"))
        }
        let service = RouteImportService(store: store)
        return await Task.detached(priority: .userInitiated) {
            Result { try service.importFile(at: url, tripID: tripID) }
        }.value
    }

    public func deleteImportedRoute(id: Int64) async -> Bool {
        guard let store else { return false }
        let service = RouteImportService(store: store)
        return await Task.detached(priority: .userInitiated) {
            (try? service.deleteRoute(id: id)) != nil
        }.value
    }

    public func assignImportedRoute(id: Int64, toTripID tripID: String?) async -> Bool {
        guard let store else { return false }
        let service = RouteImportService(store: store)
        return await Task.detached(priority: .userInitiated) {
            (try? service.assignRoute(id: id, toTripID: tripID)) != nil
        }.value
    }

    public func presentImportRoutePanel(tripID: String? = nil) async -> ImportedRoute? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.json]
        if let gpx = UTType(filenameExtension: "gpx") {
            types.append(gpx)
        }
        panel.allowedContentTypes = types
        panel.prompt = "Import"
        panel.message = "Choose a GPX track (.gpx) or Google Timeline export (.json)"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        switch await importRoute(from: url, tripID: tripID) {
        case .success(let route):
            return route
        case .failure(let error):
            alertMessage = error.localizedDescription
            return nil
        }
    }

    public func loadPlaceGPSMap(filter: PlaceFilter, kind: MediaKindFilter) async -> [Int64: PlaceGPSBreakdown] {
        guard let store else { return [:] }
        let service = RouteImportService(store: store)
        return await Task.detached(priority: .userInitiated) {
            (try? service.fetchPlaceGPSMap(filter: filter, kind: kind)) ?? [:]
        }.value
    }

    public func loadDrawerStats(placeIDs: [Int64], filter: MediaGridFilter) async -> PlaceGPSBreakdown {
        guard let store, !placeIDs.isEmpty else { return PlaceGPSBreakdown() }
        let service = RouteImportService(store: store)
        return await Task.detached(priority: .userInitiated) {
            (try? service.fetchDrawerStats(placeIDs: placeIDs, filter: filter)) ?? PlaceGPSBreakdown()
        }.value
    }

    public func loadDrawerPaths(placeIDs: [Int64], filter: MediaGridFilter) async -> [String] {
        guard let store, !placeIDs.isEmpty else { return [] }
        let service = RouteImportService(store: store)
        return await Task.detached(priority: .userInitiated) {
            (try? service.fetchDrawerPaths(placeIDs: placeIDs, filter: filter)) ?? []
        }.value
    }

    public func loadMediaMarkersInBounds(
        _ bounds: MapZoneBounds,
        filter: MediaGridFilter,
        limit: Int = 120
    ) async -> [MapMediaPoint] {
        guard let store else { return [] }
        let service = RouteImportService(store: store)
        return await Task.detached(priority: .userInitiated) {
            (try? service.fetchMediaMarkersInBounds(bounds: bounds, filter: filter, limit: limit)) ?? []
        }.value
    }

    public func loadPlaceIDsInZone(_ bounds: MapZoneBounds, filter: MediaGridFilter) async -> [Int64] {
        guard let store else { return [] }
        let service = RouteImportService(store: store)
        return await Task.detached(priority: .userInitiated) {
            (try? service.fetchPlaceIDsInZone(bounds: bounds, filter: filter)) ?? []
        }.value
    }

    public func loadCrossYearMedia(
        placeIDs: [Int64],
        kind: MediaKindFilter,
        includeInferred: Bool,
        limit: Int = 2000
    ) async -> [MediaGridRow] {
        guard let store, !placeIDs.isEmpty else { return [] }
        let service = RouteImportService(store: store)
        return await Task.detached(priority: .userInitiated) {
            (try? service.fetchCrossYearMedia(
                placeIDs: placeIDs,
                kind: kind,
                includeInferred: includeInferred,
                limit: limit
            )) ?? []
        }.value
    }
}
