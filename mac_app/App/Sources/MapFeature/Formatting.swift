import Foundation
import TLEModels

enum MonthFormat {
    /// Gregorian calendar with the user's locale. A bare `Calendar(identifier:)` has no locale
    /// and returns placeholder month symbols ("M01"…"M12").
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .autoupdatingCurrent
        return calendar
    }()
    static let longNames = calendar.standaloneMonthSymbols
    static let shortNames = calendar.shortStandaloneMonthSymbols
    private static let names = longNames

    /// "Sat 2 Nov 2024"
    static func day(_ d: LocalDateTime) -> String {
        guard let date = calendar.date(from: DateComponents(year: d.year, month: d.month, day: d.day)) else { return d.dayKey }
        let weekday = calendar.shortWeekdaySymbols[calendar.component(.weekday, from: date) - 1]
        return "\(weekday) \(d.day) \(shortNames[d.month - 1]) \(d.year)"
    }

    /// "2026-03" -> "March 2026"
    static func long(_ key: String) -> String {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 2, (1...12).contains(p[1]) else { return key }
        return "\(names[p[1] - 1]) \(p[0])"
    }

    /// "2026-03" -> "Mar 2026"
    static func short(_ key: String) -> String {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 2, (1...12).contains(p[1]) else { return key }
        return "\(names[p[1] - 1].prefix(3)) \(p[0])"
    }
}
