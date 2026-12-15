import Foundation
import TLEModels

/// Reads GPS and capture time from DJI `.SRT` subtitle sidecars.
public enum DJISRTParser {
    public static let maxBytes = 16 * 1024

    public struct Result: Sendable, Hashable {
        public var coordinate: Coordinate?
        public var captured: LocalDateTime?
    }

    private static func regex(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }
    private static let latRe = regex(#"latitude\s*[:=]\s*([+\-]?\d+\.\d+)"#)
    private static let lonRe = regex(#"longitude\s*[:=]\s*([+\-]?\d+\.\d+)"#)
    private static let oldRe = regex(#"GPS\s*\(\s*([+\-]?\d+\.\d+)\s*,\s*([+\-]?\d+\.\d+)"#)  // GPS(lon, lat, alt)
    private static let timeRe = regex(#"(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})"#)

    /// Parses SRT text (already truncated by the caller if desired).
    public static func parse(text: String) -> Result {
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        var captured: LocalDateTime?
        if let tm = timeRe.firstMatch(in: text, range: fullRange) {
            captured = DateParsing.parse(ns.substring(with: tm.range(at: 1)))?.local
        }

        // Collect latitude/longitude matches incrementally until the first valid pair is found.
        var lats: [Double?] = []
        var lons: [Double?] = []
        var validCoord: Coordinate?
        latRe.enumerateMatches(in: text, range: fullRange) { m, _, stop in
            guard let m else { return }
            lats.append(Double(ns.substring(with: m.range(at: 1))))
            if lats.count <= lons.count,
               let la = lats[lats.count - 1], let lo = lons[lats.count - 1],
               let c = GPSValidator.validated(latitude: la, longitude: lo) {
                validCoord = c
                stop.pointee = true
            }
        }
        if validCoord == nil && !lats.isEmpty {
            lonRe.enumerateMatches(in: text, range: fullRange) { m, _, stop in
                guard let m else { return }
                let idx = lons.count
                let lo = Double(ns.substring(with: m.range(at: 1)))
                lons.append(lo)
                if idx < lats.count, let la = lats[idx], let lo,
                   let c = GPSValidator.validated(latitude: la, longitude: lo) {
                    validCoord = c
                    stop.pointee = true
                }
                if lons.count >= lats.count { stop.pointee = true }
            }
        }
        if let validCoord {
            return Result(coordinate: validCoord, captured: captured)
        }

        var oldCoord: Coordinate?
        oldRe.enumerateMatches(in: text, range: fullRange) { m, _, stop in
            guard let m else { return }
            // older firmware writes longitude first
            if let lo = Double(ns.substring(with: m.range(at: 1))),
               let la = Double(ns.substring(with: m.range(at: 2))),
               let c = GPSValidator.validated(latitude: la, longitude: lo) {
                oldCoord = c
                stop.pointee = true
            }
        }
        return Result(coordinate: oldCoord, captured: captured)
    }

    /// Reads only the first 16 KB of the file. Never throws.
    public static func read(url: URL) -> Result {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Result() }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes) else { return Result() }
        return parse(text: String(decoding: data, as: UTF8.self))
    }

    /// The `.SRT` / `.srt` file next to a video (same stem), if any.
    public static func sidecarURL(forVideoAt videoURL: URL) -> URL? {
        let base = videoURL.deletingPathExtension()
        for ext in ["SRT", "srt"] {
            let candidate = base.appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}
