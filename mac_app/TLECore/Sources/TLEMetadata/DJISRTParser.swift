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

    private static func captures(_ re: NSRegularExpression, _ text: String, group: Int) -> [String] {
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: group)) }
    }

    /// Parses SRT text (already truncated by the caller if desired).
    public static func parse(text: String) -> Result {
        let captured = captures(timeRe, text, group: 1).first.flatMap { DateParsing.parse($0)?.local }
        let lats = captures(latRe, text, group: 1)
        let lons = captures(lonRe, text, group: 1)
        for (la, lo) in zip(lats, lons) {
            if let la = Double(la), let lo = Double(lo), let c = GPSValidator.validated(latitude: la, longitude: lo) {
                return Result(coordinate: c, captured: captured)
            }
        }
        let ns = text as NSString
        for m in oldRe.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            // older firmware writes longitude first
            if let lo = Double(ns.substring(with: m.range(at: 1))), let la = Double(ns.substring(with: m.range(at: 2))),
               let c = GPSValidator.validated(latitude: la, longitude: lo) {
                return Result(coordinate: c, captured: captured)
            }
        }
        return Result(coordinate: nil, captured: captured)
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
