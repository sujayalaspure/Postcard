import Foundation
import TLELibrary

public enum MarkerStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case pins      // MapKit markers sized by media count
    case dots      // small circles sized by media count (better with many places)

    public var id: String { rawValue }
    public var label: String { self == .pins ? "Pins" : "Dots" }
}

/// Everything the user can configure. Persisted as JSON in the library's `settings` table
/// (key `AppSettings.settingsKey`), so it travels with the library database.
public struct AppSettings: Codable, Sendable, Hashable {
    public var scan = ScanSettings()
    public var geocodingEnabled = true
    public var markerStyle: MarkerStyle = .pins
    public var showRoute = false
    /// When a place is selected: false keeps the current zoom, true zooms so about
    /// `selectionZoomKm` kilometres around the place are visible.
    public var zoomOnSelect = false
    public var selectionZoomKm: Double = 50
    /// Index photos and videos on this Mac (MobileCLIP + Vision) for searches like
    /// "me standing on a road". Nothing leaves the Mac.
    public var visualSearchEnabled = true

    public static let selectionZoomRange: ClosedRange<Double> = 1...1000

    public init() {}

    public static let settingsKey = "app_settings"

    private enum CodingKeys: String, CodingKey {
        case scan, geocodingEnabled, markerStyle, showRoute, zoomOnSelect, selectionZoomKm, visualSearchEnabled
    }

    /// Tolerant decoding: settings saved by older versions (missing keys) keep their values and
    /// take defaults for anything new, instead of failing to load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        scan = (try? c.decodeIfPresent(ScanSettings.self, forKey: .scan)) ?? d.scan
        geocodingEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .geocodingEnabled)) ?? d.geocodingEnabled
        markerStyle = (try? c.decodeIfPresent(MarkerStyle.self, forKey: .markerStyle)) ?? d.markerStyle
        showRoute = (try? c.decodeIfPresent(Bool.self, forKey: .showRoute)) ?? d.showRoute
        zoomOnSelect = (try? c.decodeIfPresent(Bool.self, forKey: .zoomOnSelect)) ?? d.zoomOnSelect
        selectionZoomKm = (try? c.decodeIfPresent(Double.self, forKey: .selectionZoomKm)) ?? d.selectionZoomKm
        visualSearchEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .visualSearchEnabled)) ?? d.visualSearchEnabled
    }
}

/// Year / month filter. Empty sets mean "all".
public struct PlaceFilter: Codable, Sendable, Hashable {
    public var years: Set<Int> = []
    public var months: Set<Int> = []      // 1...12

    public init(years: Set<Int> = [], months: Set<Int> = []) {
        self.years = years
        self.months = months
    }

    public static let settingsKey = "place_filter"

    /// `month` is a place month key, "YYYY-MM".
    public func matches(month: String) -> Bool {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return years.isEmpty && months.isEmpty }
        return (years.isEmpty || years.contains(parts[0])) && (months.isEmpty || months.contains(parts[1]))
    }

    public var isActive: Bool { !years.isEmpty || !months.isEmpty }
}
