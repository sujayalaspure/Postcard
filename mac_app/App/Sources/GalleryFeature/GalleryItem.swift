import Foundation
import TLEModels

/// A media item prepared for display.
struct GalleryItem: Identifiable, Hashable, Sendable {
    let media: MediaSummary
    var id: String { media.path }
    var url: URL { URL(fileURLWithPath: media.path) }
    var isVideo: Bool { media.kind == .video }
    var isInferred: Bool { media.gpsSource == .inferred }
    var fileName: String { url.lastPathComponent }

    /// Insta360 originals (.insv/.insp): not viewable here and their location is only ever
    /// inferred (the files carry no usable GPS), so the gallery leaves them out.
    static let hiddenExtensions: Set<String> = ["insv", "insp"]
    var isHiddenFormat: Bool { Self.hiddenExtensions.contains(url.pathExtension.lowercased()) }

    /// "yyyy-MM-dd" as recorded (local capture day), nil when the capture time is unknown.
    var day: String? {
        guard let s = media.capturedAt, s.count >= 10 else { return nil }
        return String(s.prefix(10))
    }

    var captureText: String? {
        guard let s = media.capturedAt, s.count >= 19 else { return media.capturedAt }
        return String(s.prefix(19)).replacingOccurrences(of: "T", with: " ")
    }

    var gpsSourceText: String? {
        switch media.gpsSource {
        case .metadata: "Embedded metadata"
        case .srt: "Video subtitle (SRT) file"
        case .exiftool: "Read with exiftool"
        case .inferred: "Location inferred from nearby photos"
        case nil: nil
        }
    }

    func tooltip(offline: Bool) -> String {
        var lines = [fileName]
        if let t = captureText { lines.append("Captured \(t)") }
        if let g = gpsSourceText { lines.append("GPS: \(g)") }
        lines.append(ByteCountFormatter.string(fromByteCount: media.size, countStyle: .file))
        if offline { lines.append("Offline: drive not connected") }
        return lines.joined(separator: "\n")
    }
}

struct DaySection: Identifiable {
    let id: String          // "yyyy-MM-dd" or "unknown"
    let title: String
    let items: [GalleryItem]
}

enum GalleryDates {
    private static var gmtCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .gmt
        return c
    }

    /// Parses "yyyy-MM-dd" (extra characters ignored) as a GMT date; formatting must also use GMT.
    static func date(fromDay s: String?) -> Date? {
        guard let s, s.count >= 10 else { return nil }
        let p = s.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return gmtCalendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    static func monthTitle(_ month: String) -> String {
        let p = month.split(separator: "-").compactMap { Int($0) }
        guard p.count == 2, let d = gmtCalendar.date(from: DateComponents(year: p[0], month: p[1], day: 1)) else { return month }
        return d.formatted(Date.FormatStyle(timeZone: .gmt).month(.wide).year())
    }

    static func dayTitle(_ day: String) -> String {
        guard let d = date(fromDay: day) else { return day }
        return d.formatted(Date.FormatStyle(timeZone: .gmt).weekday(.abbreviated).month(.abbreviated).day().year())
    }

    static func rangeTitle(first: String?, last: String?) -> String? {
        guard let a = date(fromDay: first) else { return nil }
        let style = Date.FormatStyle(timeZone: .gmt).month(.abbreviated).day().year()
        guard let b = date(fromDay: last), b != a else { return a.formatted(style) }
        let short = Date.FormatStyle(timeZone: .gmt).month(.abbreviated).day()
        let sameYear = gmtCalendar.component(.year, from: a) == gmtCalendar.component(.year, from: b)
        return "\(a.formatted(sameYear ? short : style)) – \(b.formatted(style))"
    }
}
