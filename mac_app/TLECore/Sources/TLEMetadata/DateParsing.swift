import Foundation
import TLEModels

/// A parsed capture time: local wall clock plus the UTC offset when known.
public struct ParsedDate: Sendable, Hashable {
    public var local: LocalDateTime
    public var utcOffsetMinutes: Int?
    public init(local: LocalDateTime, utcOffsetMinutes: Int?) {
        self.local = local
        self.utcOffsetMinutes = utcOffsetMinutes
    }
}

/// A date found in a filename. `hasTimeComponent` is false for date-only names and for
/// names whose time is exactly 00:00:00 (matches the Python extractor).
public struct FilenameDate: Sendable, Hashable {
    public var local: LocalDateTime
    public var hasTimeComponent: Bool
}

public enum DateParsing {
    public static let minYear = 1990
    private static let gregorianCalendar = Calendar(identifier: .gregorian)

    public static func yearIsPlausible(_ year: Int, now: Date = Date()) -> Bool {
        let current = gregorianCalendar.component(.year, from: now)
        return year >= minYear && year <= current + 1
    }

    private static let dateRegex = try! NSRegularExpression(
        pattern: #"(\d{4})[:\-](\d{2})[:\-](\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?\s*(Z|[+\-]\d{2}:?\d{2})?"#)

    private static let filenameRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?<!\d)(\d{4})[-_]?(\d{2})[-_]?(\d{2})[-_ T]?(\d{2})[-_.:]?(\d{2})[-_.:]?(\d{2})(?!\d)"#),
        try! NSRegularExpression(pattern: #"(?<!\d)(\d{4})[-_]?(\d{2})[-_]?(\d{2})(?!\d)"#),
    ]

    private static func groups(_ match: NSTextCheckingResult, in string: String) -> [String?] {
        (1..<match.numberOfRanges).map { i in
            let r = match.range(at: i)
            guard r.location != NSNotFound, let range = Range(r, in: string) else { return nil }
            return String(string[range])
        }
    }

    /// Parses "+05:30", "-0800", "+05", "Z" to minutes.
    public static func parseOffsetMinutes(_ value: String?) -> Int? {
        guard let value else { return nil }
        let s = value.trimmingCharacters(in: .whitespaces)
        if s == "Z" || s == "z" { return 0 }
        guard let sign = s.first, sign == "+" || sign == "-" else { return nil }
        let digits = s.dropFirst().filter(\.isNumber)
        guard digits.count == 2 || digits.count == 4, let hh = Int(digits.prefix(2)) else { return nil }
        let mm = digits.count == 4 ? (Int(digits.suffix(2)) ?? 0) : 0
        guard hh <= 23, mm <= 59 else { return nil }
        let total = hh * 60 + mm
        return sign == "-" ? -total : total
    }

    /// Parses EXIF ("2025:05:03 19:23:49"), ISO 8601 and QuickTime date strings.
    /// - Values with an explicit offset keep their local wall time and report the offset.
    /// - Values with "Z", or no offset when `assumeUTC` is true, are converted to this Mac's timezone.
    public static func parse(_ value: String?, assumeUTC: Bool = false) -> ParsedDate? {
        guard let value else { return nil }
        let ns = value as NSString
        guard let m = dateRegex.firstMatch(in: value, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let g = groups(m, in: value)
        guard let y = g[0].flatMap(Int.init), let mo = g[1].flatMap(Int.init), let d = g[2].flatMap(Int.init),
              let h = g[3].flatMap(Int.init), let mi = g[4].flatMap(Int.init) else { return nil }
        let s = g[5].flatMap(Int.init) ?? 0
        guard let local = LocalDateTime(validating: y, mo, d, h, mi, s) else { return nil }
        let tz = g[6]
        var result = ParsedDate(local: local, utcOffsetMinutes: parseOffsetMinutes(tz))
        if tz == "Z" || (assumeUTC && tz == nil) {
            guard let date = utcDate(local) else { return nil }
            result = fromUTC(date)
        }
        return yearIsPlausible(result.local.year) ? result : nil
    }

    private static func utcDate(_ l: LocalDateTime) -> Date? {
        Date(timeIntervalSince1970: TimeInterval(l.naiveSecondsSince1970))
    }

    /// Converts an absolute instant to this Mac's local wall time.
    public static func fromUTC(_ date: Date, timeZone: TimeZone = .current) -> ParsedDate {
        ParsedDate(local: LocalDateTime(date: date, timeZone: timeZone),
                   utcOffsetMinutes: timeZone.secondsFromGMT(for: date) / 60)
    }

    /// Like `fromUTC` but nil when the year is implausible.
    public static func localFromInstant(_ date: Date) -> ParsedDate? {
        let p = fromUTC(date)
        return yearIsPlausible(p.local.year) ? p : nil
    }

    /// Extracts a capture time from names like DJI_20250503191149_0088_D.MP4,
    /// IMG_20250503_191149.jpg, "2025-05-03 19.11.49.mov" or "20250503".
    public static func fromFilename(_ name: String) -> FilenameDate? {
        let ns = name as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        @inline(__always)
        func intGroup(_ m: NSTextCheckingResult, _ idx: Int) -> Int? {
            guard idx < m.numberOfRanges else { return nil }
            let r = m.range(at: idx)
            guard r.location != NSNotFound, let range = Range(r, in: name) else { return nil }
            return Int(name[range])
        }
        var found: FilenameDate?
        for regex in filenameRegexes {
            regex.enumerateMatches(in: name, range: fullRange) { m, _, stop in
                guard let m,
                      let y = intGroup(m, 1), yearIsPlausible(y),
                      let mo = intGroup(m, 2), let d = intGroup(m, 3) else { return }
                let h = intGroup(m, 4) ?? 0
                let mi = intGroup(m, 5) ?? 0
                let s = intGroup(m, 6) ?? 0
                guard let l = LocalDateTime(validating: y, mo, d, h, mi, s) else { return }
                found = FilenameDate(local: l, hasTimeComponent: l.hour != 0 || l.minute != 0 || l.second != 0)
                stop.pointee = true
            }
            if let found { return found }
        }
        return nil
    }
}
