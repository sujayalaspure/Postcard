// Import / export of the library (own JSON format and the Python app's travel_data.json).

import Foundation
import TLEExtraction
import TLEMetadata
import TLEModels
import TLEStore

public struct ImportSummary: Codable, Sendable, Hashable {
    public var mediaImported: Int
    public var foldersAdded: Int
    public var placesNamed: Int
    public var skipped: Int
    public var notes: [String]

    public init(mediaImported: Int = 0, foldersAdded: Int = 0, placesNamed: Int = 0, skipped: Int = 0, notes: [String] = []) {
        self.mediaImported = mediaImported
        self.foldersAdded = foldersAdded
        self.placesNamed = placesNamed
        self.skipped = skipped
        self.notes = notes
    }
}

public enum LibraryInterchangeError: Error, Sendable, Equatable {
    case notImplemented
    case unsupportedFormat(String)
}

public enum LibraryInterchange {
    static let formatName = "travel-location-extractor-library"
    static let formatVersion = 1
    /// Imported names are matched to the nearest place in the same month within this distance.
    static let nameMatchKm = 3.0

    // MARK: Export format

    struct ExportFolder: Codable {
        var path: String
        var volumeUUID: String?
        var volumeName: String?
        var lastScanAt: String?
    }

    struct ExportPlace: Codable {
        var clusterID: String
        var month: String
        var latitude: Double
        var longitude: Double
        var name: String?
        var country: String?
        var nameIsManual: Bool
    }

    struct ExportFile: Codable {
        var format: String
        var version: Int
        var exportedAt: String
        var folders: [ExportFolder]
        var media: [MediaRecord]
        var places: [ExportPlace]
    }

    // MARK: Export

    /// Writes the whole library (folders, media records, places with names) as one JSON file.
    public static func exportLibrary(store: LibraryStore, to url: URL) throws {
        let folders = try store.folders()
        let media = try store.allRecords(underFolders: folders.map(\.path)).map(LibraryService.strippingInferred)
        let places = try store.makeQueries().allPlaces()
        let file = ExportFile(
            format: formatName, version: formatVersion,
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            folders: folders.map { ExportFolder(path: $0.path, volumeUUID: $0.volumeUUID,
                                                volumeName: $0.volumeName, lastScanAt: $0.lastScanAt) },
            media: media,
            places: places.map { ExportPlace(clusterID: $0.clusterID, month: $0.month, latitude: $0.latitude,
                                             longitude: $0.longitude, name: $0.name, country: $0.country,
                                             nameIsManual: $0.nameIsManual) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(file).write(to: url, options: .atomic)
    }

    // MARK: Import

    /// Imports a file written by `exportLibrary`, merging into the current library.
    public static func importLibrary(store: LibraryStore, from url: URL, settings: ScanSettings) throws -> ImportSummary {
        let data = try Data(contentsOf: url)
        let file: ExportFile
        do {
            file = try JSONDecoder().decode(ExportFile.self, from: data)
        } catch {
            if let probe = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let format = probe["format"] as? String, format != formatName {
                throw LibraryInterchangeError.unsupportedFormat("Unknown format \"\(format)\"")
            }
            throw LibraryInterchangeError.unsupportedFormat("Not a Travel Location Extractor library file")
        }
        guard file.format == formatName else {
            throw LibraryInterchangeError.unsupportedFormat("Unknown format \"\(file.format)\"")
        }
        guard file.version == formatVersion else {
            throw LibraryInterchangeError.unsupportedFormat("Unsupported version \(file.version)")
        }

        var summary = ImportSummary()
        let existing = Set(try store.folders().map(\.path))
        var roots: [String] = []
        for folder in file.folders {
            let path = PathNormalizer.normalize(folder.path)
            try store.addFolder(path: path, volumeUUID: folder.volumeUUID, volumeName: folder.volumeName)
            if let scanned = folder.lastScanAt, let date = ISO8601DateFormatter().date(from: scanned) {
                try? store.updateFolder(path: path, lastScanAt: date)
            }
            roots.append(path)
            if !existing.contains(path) { summary.foldersAdded += 1 }
        }

        var byRoot: [String: [MediaRecord]] = [:]
        var seen = Set<String>()
        for record in file.media {
            guard seen.insert(record.file.path).inserted else { summary.skipped += 1; continue }
            let root = longestRoot(for: record.file.path, in: roots) ?? record.file.folderPath
            byRoot[root, default: []].append(record)
        }
        for (root, records) in byRoot {
            for chunk in chunks(records, 500) { try store.upsertMedia(chunk, folderPath: root) }
            summary.mediaImported += records.count
        }
        let addedRoots = Set(byRoot.keys).subtracting(roots).subtracting(existing)
        summary.foldersAdded += addedRoots.count

        try LibraryService(store: store).rebuildPlaces(settings: settings)
        let names = file.places.compactMap { p -> NameHint? in
            guard let name = p.name, !name.isEmpty else { return nil }
            return NameHint(clusterID: p.clusterID, month: p.month,
                            coordinate: Coordinate(latitude: p.latitude, longitude: p.longitude),
                            name: name, country: p.country, manual: p.nameIsManual)
        }
        summary.placesNamed = try applyNames(names, store: store)
        return summary
    }

    // MARK: Legacy import

    /// Imports the Python web app's `travel_data.json` (media from its cache, place names from
    /// its locations), then rebuilds places and applies the old names.
    public static func importLegacyTravelData(store: LibraryStore, from url: URL, settings: ScanSettings) throws -> ImportSummary {
        let data = try Data(contentsOf: url)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LibraryInterchangeError.unsupportedFormat("Not a travel_data.json file")
        }
        guard root["cache"] is [String: Any] || root["locations"] is [Any] else {
            throw LibraryInterchangeError.unsupportedFormat("travel_data.json has no cache or locations")
        }

        var summary = ImportSummary()
        var records: [MediaRecord] = []
        var seen = Set<String>()
        var noCoordinate = 0

        let cache = root["cache"] as? [String: Any] ?? [:]
        for (_, raw) in cache {
            guard let entry = raw as? [String: Any],
                  let rawPath = (entry["path"] as? String) ?? ((entry["data"] as? [String: Any])?["photo_path"] as? String),
                  rawPath.hasPrefix("/") else { summary.skipped += 1; continue }
            let path = PathNormalizer.normalize(rawPath)
            guard seen.insert(path).inserted else { summary.skipped += 1; continue }
            let d = entry["data"] as? [String: Any] ?? [:]

            let ext = (path as NSString).pathExtension.lowercased()
            let kind: MediaKind
            switch d["media_type"] as? String {
            case "video": kind = .video
            case "photo": kind = .photo
            default: kind = FolderScanner.videoExtensions.contains(ext) ? .video : .photo
            }

            var coordinate: Coordinate?
            if let lat = number(d["lat"]), let lon = number(d["lon"]) {
                coordinate = GPSValidator.validated(latitude: lat, longitude: lon)
            }
            var gpsSource: GPSSource?
            if coordinate != nil {
                gpsSource = (d["gps_source"] as? String) == "srt" ? .srt : .metadata
            } else {
                noCoordinate += 1
            }
            let captured = (d["date"] as? String).flatMap(parseLegacyDate)
            let dateSource = captured == nil ? nil : mapLegacyDateSource(d["date_source"] as? String)

            let file = MediaFile(path: path, size: Int64(number(entry["size"]) ?? 0),
                                 mtime: number(entry["mtime"]) ?? 0, kind: kind)
            let meta = ExtractedMetadata(coordinate: coordinate, gpsSource: gpsSource, captured: captured,
                                         utcOffsetMinutes: nil, dateSource: dateSource)
            records.append(MediaRecord(file: file, metadata: meta, extractorVersion: 0))
        }

        // Library folders: longest common directory per volume.
        let roots = deriveFolderRoots(paths: records.map(\.file.path))
        let existing = Set(try store.folders().map(\.path))
        for r in roots {
            try store.addFolder(path: r, volumeName: volumeName(of: r))
            if !existing.contains(r) { summary.foldersAdded += 1 }
        }
        var byRoot: [String: [MediaRecord]] = [:]
        for record in records {
            let r = longestRoot(for: record.file.path, in: roots) ?? record.file.folderPath
            byRoot[r, default: []].append(record)
        }
        for (r, recs) in byRoot {
            for chunk in chunks(recs, 500) { try store.upsertMedia(chunk, folderPath: r) }
        }
        summary.mediaImported = records.count

        try LibraryService(store: store).rebuildPlaces(settings: settings)

        var hints: [NameHint] = []
        for case let loc as [String: Any] in (root["locations"] as? [Any] ?? []) {
            guard let name = (loc["location_name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
                  let lat = number(loc["latitude"]), let lon = number(loc["longitude"]),
                  let c = GPSValidator.validated(latitude: lat, longitude: lon),
                  let month = parseLegacyMonth(loc["month"] as? String) else { continue }
            hints.append(NameHint(clusterID: loc["cluster_id"] as? String ?? "", month: month, coordinate: c,
                                  name: name, country: nil, manual: false, matchByClusterID: false))
        }
        summary.placesNamed = try applyNames(hints, store: store)

        summary.notes.append("Folder roots chosen: " + (roots.isEmpty ? "none" : roots.joined(separator: ", ")))
        if noCoordinate > 0 { summary.notes.append("\(noCoordinate) files had no coordinates") }
        if summary.skipped > 0 { summary.notes.append("\(summary.skipped) entries skipped (duplicates or unusable paths)") }
        summary.notes.append("Imported files will be re-read with the new readers on the next scan")
        return summary
    }

    // MARK: Name matching

    struct NameHint {
        var clusterID: String
        var month: String
        var coordinate: Coordinate
        var name: String
        var country: String?
        var manual: Bool
        var matchByClusterID = true
    }

    /// Applies names: same (clusterID, month) first, else nearest place in the same month within 3 km.
    static func applyNames(_ hints: [NameHint], store: LibraryStore) throws -> Int {
        guard !hints.isEmpty else { return 0 }
        let places = try store.allPlaceCoordinates()
        typealias PlaceTarget = (id: Int64, clusterID: String, month: String, lat: Double, lon: Double)
        var byKey: [String: PlaceTarget] = [:]
        byKey.reserveCapacity(places.count)
        var byMonth: [String: [PlaceTarget]] = [:]
        for p in places {
            byKey[p.clusterID + "|" + p.month] = p
            byMonth[p.month, default: []].append(p)
        }
        var batch: [(id: Int64, name: String, country: String?, manual: Bool)] = []
        batch.reserveCapacity(hints.count)
        // Manual names last so they win over automatic hints for the same place.
        for hint in hints.sorted(by: { !$0.manual && $1.manual }) {
            var target: PlaceTarget?
            if hint.matchByClusterID { target = byKey[hint.clusterID + "|" + hint.month] }
            if target == nil {
                var best = nameMatchKm
                for p in byMonth[hint.month] ?? [] {
                    let d = Haversine.distanceKm(hint.coordinate, Coordinate(latitude: p.lat, longitude: p.lon))
                    if d <= best { best = d; target = p }
                }
            }
            guard let target else { continue }
            batch.append((id: target.id, name: hint.name, country: hint.country, manual: hint.manual))
        }
        return try store.applyPlaceNameHints(batch)
    }

    // MARK: Helpers

    static func chunks<T>(_ items: [T], _ size: Int) -> [[T]] {
        stride(from: 0, to: items.count, by: size).map { Array(items[$0..<min($0 + size, items.count)]) }
    }

    static func longestRoot(for path: String, in roots: [String]) -> String? {
        roots.filter { $0 == "/" || path.hasPrefix($0 + "/") }.max(by: { $0.count < $1.count })
    }

    static func number(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }

    /// "2025-02-27T22:34:17" (also "2025-02-27 22:34:17" and strings with fractions/offsets: wall time kept).
    static func parseLegacyDate(_ s: String) -> LocalDateTime? {
        var t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "T")
        if t.count == 10 { t += "T00:00:00" }
        guard t.count >= 19 else { return nil }
        return LocalDateTime(isoString: String(t.prefix(19)))
    }

    /// "May 2025" -> "2025-05".
    static func parseLegacyMonth(_ s: String?) -> String? {
        guard let s else { return nil }
        let parts = s.split(separator: " ")
        guard parts.count == 2, let year = Int(parts[1]) else { return nil }
        let names = ["january", "february", "march", "april", "may", "june", "july", "august",
                     "september", "october", "november", "december"]
        let m = parts[0].lowercased()
        guard let i = names.firstIndex(where: { $0 == m || $0.hasPrefix(m) && m.count >= 3 }) else { return nil }
        return String(format: "%04d-%02d", year, i + 1)
    }

    static func mapLegacyDateSource(_ s: String?) -> DateSource? {
        guard let s, !s.isEmpty else { return nil }
        switch s {
        case "EXIF:DateTimeOriginal": return .exifOriginal
        case "EXIF:CreateDate": return .exifDigitized
        case "Keys:CreationDate", "QuickTime:CreationDate": return .quicktimeCreation
        case "srt": return .srt
        case "filename": return .filename
        case "QuickTime:CreateDate", "QuickTime:MediaCreateDate": return .quicktimeUTC
        case "EXIF:ModifyDate": return .tiffDateTime
        case "mtime": return .mtime
        default:
            if s.hasPrefix("XMP:") { return .exifDigitized }
            return nil
        }
    }

    /// "/Volumes/<name>/…" -> volume "<name>"; everything else is the internal disk.
    static func volumeKey(of path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count >= 2, parts[0] == "Volumes" { return "/Volumes/" + parts[1] }
        return "/"
    }

    static func volumeName(of path: String) -> String? {
        let key = volumeKey(of: path)
        return key == "/" ? nil : String(key.dropFirst("/Volumes/".count))
    }

    /// Longest common directory of each volume's files (internal-disk files that only share "/"
    /// are split by their first path component instead).
    static func deriveFolderRoots(paths: [String]) -> [String] {
        var groups: [String: [[Substring]]] = [:]
        for p in paths {
            let dir = (p as NSString).deletingLastPathComponent
            var key = volumeKey(of: p)
            if key == "/", let first = dir.split(separator: "/").first { key = "/" + first }
            groups[key, default: []].append(dir.split(separator: "/", omittingEmptySubsequences: true))
        }
        var roots: [String] = []
        for (_, dirs) in groups {
            guard var common = dirs.first else { continue }
            for d in dirs.dropFirst() {
                var n = 0
                while n < common.count, n < d.count, common[n] == d[n] { n += 1 }
                common = Array(common[0..<n])
                if common.isEmpty { break }
            }
            roots.append("/" + common.joined(separator: "/"))
        }
        return roots.sorted()
    }
}
