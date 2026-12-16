// Shared value types for TLECore. Every other target depends on these, so changes here
// affect metadata reading, extraction, storage and the MCP server alike.

import Foundation

/// Bump whenever extraction rules change so cached rows are re-read on the next scan.
public let currentExtractorVersion = 2

// MARK: - Enums

public enum MediaKind: String, Codable, Sendable, CaseIterable {
    case photo
    case video
}

/// Where a file's coordinates came from.
public enum GPSSource: String, Codable, Sendable, CaseIterable {
    case metadata   // EXIF GPS (photos) or QuickTime ISO 6709 (videos)
    case srt        // DJI .SRT sidecar
    case exiftool   // bundled exiftool fallback (Insta360 etc.)
    case inferred   // borrowed from the closest-in-time geotagged file
}

/// Where a file's capture time came from, roughly in order of trust.
public enum DateSource: String, Codable, Sendable, CaseIterable {
    case exifOriginal        // EXIF DateTimeOriginal
    case exifDigitized       // EXIF DateTimeDigitized
    case quicktimeCreation   // com.apple.quicktime.creationdate (local time + offset)
    case srt                 // DJI .SRT first-frame time (local)
    case filename            // e.g. DJI_20250503191149, IMG_20250503_191149
    case quicktimeUTC        // QuickTime creation date in UTC, converted to local
    case tiffDateTime        // TIFF DateTime (last modified / edited time)
    case exiftool            // date read by the exiftool fallback
    case mtime               // file modification time (last resort)

    /// Whether this timestamp is trustworthy enough to borrow GPS from a nearby-in-time file.
    public var isReliableForInference: Bool {
        switch self {
        case .tiffDateTime, .mtime: return false
        default: return true
        }
    }
}

// MARK: - Coordinates

public struct Coordinate: Codable, Sendable, Hashable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// Borrowed GPS location from a nearby-in-time geotagged file.
public struct InferredLocation: Codable, Sendable, Hashable {
    public var coordinate: Coordinate
    public var anchorPath: String
    /// Signed delta in seconds: `Int(targetCaptured - anchorCaptured)`.
    public var deltaSec: Int

    public init(coordinate: Coordinate, anchorPath: String, deltaSec: Int) {
        self.coordinate = coordinate
        self.anchorPath = anchorPath
        self.deltaSec = deltaSec
    }
}

// MARK: - Local date-time

/// A wall-clock capture time with no timezone attached ("2025-05-03T19:23:49").
///
/// Travel photos are grouped by the local day and month where they were taken, so we keep the
/// local wall time exactly as the camera recorded it and store the UTC offset separately
/// (`ExtractedMetadata.utcOffsetMinutes`) when the source provides one.
public struct LocalDateTime: Codable, Sendable, Hashable, Comparable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int
    public var hour: Int
    public var minute: Int
    public var second: Int

    public init(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
    }

    private static let utcTimeZone = TimeZone(secondsFromGMT: 0)!

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utcTimeZone
        return calendar
    }()

    @inline(__always)
    private static func daysInMonth(_ month: Int, year: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) ? 29 : 28
        default: return 0
        }
    }

    /// Validating initializer: returns nil for impossible dates (e.g. 2025-02-30, 0000-00-00).
    public init?(validating year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) {
        guard year >= 1, (1...12).contains(month), (0...23).contains(hour),
              (0...59).contains(minute), (0...60).contains(second) else { return nil }
        let maxDay = Self.daysInMonth(month, year: year)
        guard day >= 1 && day <= maxDay else { return nil }
        self.init(year: year, month: month, day: day, hour: hour, minute: minute, second: min(second, 59))
    }

    /// Parses "YYYY-MM-DDTHH:MM:SS" (the format produced by `isoString`).
    public init?(isoString: String) {
        let bytes = Array(isoString.utf8)
        if bytes.count == 19,
           bytes[4] == 45, bytes[7] == 45, bytes[10] == 84, bytes[13] == 58, bytes[16] == 58,
           let y = Self.parseDigits(bytes, 0, 4),
           let mo = Self.parseDigits(bytes, 5, 2),
           let d = Self.parseDigits(bytes, 8, 2),
           let h = Self.parseDigits(bytes, 11, 2),
           let mi = Self.parseDigits(bytes, 14, 2),
           let s = Self.parseDigits(bytes, 17, 2) {
            self.init(validating: y, mo, d, h, mi, s)
            return
        }
        let parts = isoString.split(whereSeparator: { "-T:".contains($0) }).compactMap { Int($0) }
        guard parts.count == 6 else { return nil }
        self.init(validating: parts[0], parts[1], parts[2], parts[3], parts[4], parts[5])
    }

    @inline(__always)
    private static func parseDigits(_ bytes: [UInt8], _ start: Int, _ count: Int) -> Int? {
        var v = 0
        for i in start..<(start + count) {
            let b = bytes[i]
            guard b >= 48 && b <= 57 else { return nil }
            v = v * 10 + Int(b - 48)
        }
        return v
    }

    /// Interprets a `Date` in the given timezone (default: this Mac's current timezone).
    public init(date: Date, timeZone: TimeZone = .current) {
        let calendar: Calendar
        if timeZone == Self.utcTimeZone {
            calendar = Self.utcCalendar
        } else {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = timeZone
            calendar = c
        }
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        self.init(year: c.year!, month: c.month!, day: c.day!, hour: c.hour!, minute: c.minute!, second: c.second!)
    }

    @inline(__always)
    private static func writeTwoDigits(_ v: Int, into buf: UnsafeMutablePointer<UInt8>, at offset: Int) {
        let clamped = max(0, min(99, v))
        buf[offset] = UInt8(48 + clamped / 10)
        buf[offset + 1] = UInt8(48 + clamped % 10)
    }

    @inline(__always)
    private static func writeFourDigits(_ v: Int, into buf: UnsafeMutablePointer<UInt8>, at offset: Int) {
        let clamped = max(0, min(9999, v))
        buf[offset] = UInt8(48 + (clamped / 1000) % 10)
        buf[offset + 1] = UInt8(48 + (clamped / 100) % 10)
        buf[offset + 2] = UInt8(48 + (clamped / 10) % 10)
        buf[offset + 3] = UInt8(48 + clamped % 10)
    }

    /// "2025-05-03T19:23:49"
    public var isoString: String {
        guard year >= 0 && year <= 9999 else {
            return String(format: "%04d-%02d-%02dT%02d:%02d:%02d", year, month, day, hour, minute, second)
        }
        return String(unsafeUninitializedCapacity: 19) { buf in
            let p = buf.baseAddress!
            Self.writeFourDigits(year, into: p, at: 0)
            p[4] = 45
            Self.writeTwoDigits(month, into: p, at: 5)
            p[7] = 45
            Self.writeTwoDigits(day, into: p, at: 8)
            p[10] = 84
            Self.writeTwoDigits(hour, into: p, at: 11)
            p[13] = 58
            Self.writeTwoDigits(minute, into: p, at: 14)
            p[16] = 58
            Self.writeTwoDigits(second, into: p, at: 17)
            return 19
        }
    }

    /// "2025-05" (the month key used for places)
    public var monthKey: String {
        guard year >= 0 && year <= 9999 else {
            return String(format: "%04d-%02d", year, month)
        }
        return String(unsafeUninitializedCapacity: 7) { buf in
            let p = buf.baseAddress!
            Self.writeFourDigits(year, into: p, at: 0)
            p[4] = 45
            Self.writeTwoDigits(month, into: p, at: 5)
            return 7
        }
    }

    /// "2025-05-03"
    public var dayKey: String {
        guard year >= 0 && year <= 9999 else {
            return String(format: "%04d-%02d-%02d", year, month, day)
        }
        return String(unsafeUninitializedCapacity: 10) { buf in
            let p = buf.baseAddress!
            Self.writeFourDigits(year, into: p, at: 0)
            p[4] = 45
            Self.writeTwoDigits(month, into: p, at: 5)
            p[7] = 45
            Self.writeTwoDigits(day, into: p, at: 8)
            return 10
        }
    }

    /// Seconds since 1970 treating the wall time as if it were UTC. Only meaningful for
    /// differences between two LocalDateTime values (e.g. "within 30 minutes").
    public var naiveSecondsSince1970: Int {
        // Howard Hinnant's civil-from-days formula (proleptic Gregorian, exact for all modern dates).
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146097 + doe - 719468
        return days * 86_400 + hour * 3_600 + minute * 60 + second
    }

    /// Returns a new `LocalDateTime` shifted by `seconds` (positive or negative).
    public func adding(seconds: Int) -> LocalDateTime {
        guard seconds != 0 else { return self }
        let shifted = naiveSecondsSince1970 + seconds
        return Self(date: Date(timeIntervalSince1970: TimeInterval(shifted)), timeZone: Self.utcTimeZone)
    }

    /// ISO 8601 with offset when known: "2025-05-03T19:23:49+05:30", else "2025-05-03T19:23:49".
    public func isoString(utcOffsetMinutes: Int?) -> String {
        guard let offset = utcOffsetMinutes else { return isoString }
        let sign = offset < 0 ? "-" : "+"
        return isoString + String(format: "%@%02d:%02d", sign, abs(offset) / 60, abs(offset) % 60)
    }

    public var description: String { isoString }

    public static func < (lhs: LocalDateTime, rhs: LocalDateTime) -> Bool {
        (lhs.year, lhs.month, lhs.day, lhs.hour, lhs.minute, lhs.second)
            < (rhs.year, rhs.month, rhs.day, rhs.hour, rhs.minute, rhs.second)
    }
}

// MARK: - Files and extraction results

/// A media file found by the scanner, before its metadata is read.
public struct MediaFile: Codable, Sendable, Hashable {
    public var path: String          // absolute, standardized
    public var size: Int64
    public var mtime: Double         // seconds since 1970 (file modification date)
    public var kind: MediaKind

    public init(path: String, size: Int64, mtime: Double, kind: MediaKind) {
        self.path = path
        self.size = size
        self.mtime = mtime
        self.kind = kind
    }

    public var url: URL { URL(fileURLWithPath: path) }
    public var fileExtension: String { (path as NSString).pathExtension.lowercased() }
    public var folderPath: String { (path as NSString).deletingLastPathComponent }
}

/// What a MetadataReader learned about one file.
public struct ExtractedMetadata: Codable, Sendable, Hashable {
    public var coordinate: Coordinate?
    public var gpsSource: GPSSource?
    public var captured: LocalDateTime?
    public var utcOffsetMinutes: Int?
    public var dateSource: DateSource?
    public var cameraModel: String?
    public var durationSec: Double?

    public init(coordinate: Coordinate? = nil, gpsSource: GPSSource? = nil,
                captured: LocalDateTime? = nil, utcOffsetMinutes: Int? = nil,
                dateSource: DateSource? = nil, cameraModel: String? = nil,
                durationSec: Double? = nil) {
        self.coordinate = coordinate
        self.gpsSource = gpsSource
        self.captured = captured
        self.utcOffsetMinutes = utcOffsetMinutes
        self.dateSource = dateSource
        self.cameraModel = cameraModel
        self.durationSec = durationSec
    }

    public static let empty = ExtractedMetadata()
}

/// One file plus everything extracted from it. This is what gets cached in the database.
public struct MediaRecord: Codable, Sendable, Hashable {
    public var file: MediaFile
    public var metadata: ExtractedMetadata
    public var extractorVersion: Int
    public var locationOverridden: Bool
    public var manualCoordinate: Coordinate?

    public init(file: MediaFile, metadata: ExtractedMetadata, extractorVersion: Int = currentExtractorVersion,
                locationOverridden: Bool = false, manualCoordinate: Coordinate? = nil) {
        self.file = file
        self.metadata = metadata
        self.extractorVersion = extractorVersion
        self.locationOverridden = locationOverridden
        self.manualCoordinate = manualCoordinate
    }

    /// Coordinate to use for clustering/display: manual override when `locationOverridden` is set,
    /// otherwise the extracted/inferred metadata coordinate. Returns `nil` when cleared.
    public var effectiveCoordinate: Coordinate? {
        if locationOverridden { return manualCoordinate }
        return metadata.coordinate
    }
}

/// Reads GPS + capture time for a file. Implementations must be safe to call concurrently.
/// Readers never throw: unreadable files return metadata with nil fields.
public protocol MetadataReader: Sendable {
    func read(_ file: MediaFile) async -> ExtractedMetadata
}

/// Lightweight cache key used to decide whether a file must be re-read on rescan.
public struct CacheKey: Codable, Sendable, Hashable {
    public var size: Int64
    public var mtime: Double
    public var extractorVersion: Int

    public init(size: Int64, mtime: Double, extractorVersion: Int) {
        self.size = size
        self.mtime = mtime
        self.extractorVersion = extractorVersion
    }
}

// MARK: - Places

/// A cluster of media for one month: the unit shown as a marker on the map.
public struct PlaceRecord: Codable, Sendable, Hashable {
    public var clusterID: String            // stable, derived from the centre: "cluster_14.09_74.49"
    public var month: String                // "YYYY-MM"
    public var center: Coordinate           // mean of this month's member coordinates
    public var mediaPaths: [String]
    public var firstCaptured: LocalDateTime?
    public var lastCaptured: LocalDateTime?

    public init(clusterID: String, month: String, center: Coordinate, mediaPaths: [String],
                firstCaptured: LocalDateTime?, lastCaptured: LocalDateTime?) {
        self.clusterID = clusterID
        self.month = month
        self.center = center
        self.mediaPaths = mediaPaths
        self.firstCaptured = firstCaptured
        self.lastCaptured = lastCaptured
    }
}

// MARK: - Progress

public struct ScanProgress: Sendable, Hashable {
    public enum Phase: String, Sendable { case scanning, reading, clustering, saving, done, cancelled }

    public var phase: Phase
    public var filesTotal: Int
    public var filesDone: Int
    public var cacheHits: Int
    public var currentFolder: String?
    public var filesPerSecond: Double

    public init(phase: Phase, filesTotal: Int = 0, filesDone: Int = 0, cacheHits: Int = 0,
                currentFolder: String? = nil, filesPerSecond: Double = 0) {
        self.phase = phase
        self.filesTotal = filesTotal
        self.filesDone = filesDone
        self.cacheHits = cacheHits
        self.currentFolder = currentFolder
        self.filesPerSecond = filesPerSecond
    }
}

// MARK: - Paths

public enum PathNormalizer {
    /// Absolute, tilde-expanded path with "." / ".." resolved and no trailing slash, without
    /// touching the file system. Unlike `URL.standardizedFileURL` / `standardizingPath`, it never
    /// rewrites real paths (e.g. it keeps "/private/tmp/…" as given), so stored paths match what
    /// other tools (Finder, exiftool, the Python app) report.
    public static func normalize(_ path: String, relativeTo base: String = FileManager.default.currentDirectoryPath) -> String {
        var p = (path as NSString).expandingTildeInPath
        if !p.hasPrefix("/") { p = base + "/" + p }
        var parts: [Substring] = []
        for component in p.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(component)
            }
        }
        return "/" + parts.joined(separator: "/")
    }
}
