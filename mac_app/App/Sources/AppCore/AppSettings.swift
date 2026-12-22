import Foundation
import TLELibrary

public enum UIVersion: String, Codable, Sendable, CaseIterable, Identifiable {
    case v1
    case v2

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .v1: "Classic"
        case .v2: "Postcard"
        }
    }
}

/// Sidebar entries of the Settings window.
public enum SettingsPane: Sendable, CaseIterable, Identifiable {
    case you, map, places, search, models, scanning, library, agents, about

    public var id: Self { self }  // List selection matches rows by id

    /// Panes with at least one option the given interface uses.
    public static func panes(for version: UIVersion) -> [SettingsPane] {
        // Only Postcard uses stories, speech, and the You and things filters.
        allCases.filter { ($0 != .models && $0 != .you) || version == .v2 }
    }
}

public enum MarkerStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case pins      // MapKit markers sized by media count
    case dots      // small circles sized by media count (better with many places)

    public var id: String { rawValue }
    public var label: String { self == .pins ? "Pins" : "Dots" }
}

public enum PostcardVLMVariant: String, Codable, Sendable, CaseIterable, Identifiable {
    case qwen3VL4B = "mlx-community/Qwen3-VL-4B-Instruct-4bit"
    case qwen3VL2B = "mlx-community/Qwen3-VL-2B-Instruct-4bit"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .qwen3VL4B: "Qwen3-VL-4B-Instruct-4bit (Default)"
        case .qwen3VL2B: "Qwen3-VL-2B-Instruct-4bit (Lightweight)"
        }
    }

    public var shortName: String {
        switch self {
        case .qwen3VL4B: "Qwen3-VL-4B-Instruct-4bit"
        case .qwen3VL2B: "Qwen3-VL-2B-Instruct-4bit"
        }
    }
}

/// Everything the user can configure. Persisted as JSON in the library's `settings` table
/// (key `AppSettings.settingsKey`), so it travels with the library database.
public struct AppSettings: Codable, Sendable, Hashable {
    public var uiVersion: UIVersion = .v1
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
    /// Automatically choose a representative cover photo for places without a manual cover.
    public var autoPlaceCovers = true
    /// Local VLM model variant used for V2 story generation during background indexing.
    public var vlmVariant: PostcardVLMVariant = .qwen3VL4B

    public static let selectionZoomRange: ClosedRange<Double> = 1...1000

    public init() {}

    public static let settingsKey = "app_settings"

    private enum CodingKeys: String, CodingKey {
        case uiVersion, scan, geocodingEnabled, markerStyle, showRoute, zoomOnSelect, selectionZoomKm, visualSearchEnabled, autoPlaceCovers, vlmVariant
    }

    /// Tolerant decoding: settings saved by older versions (missing keys) keep their values and
    /// take defaults for anything new, instead of failing to load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        uiVersion = (try? c.decodeIfPresent(UIVersion.self, forKey: .uiVersion)) ?? d.uiVersion
        scan = (try? c.decodeIfPresent(ScanSettings.self, forKey: .scan)) ?? d.scan
        geocodingEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .geocodingEnabled)) ?? d.geocodingEnabled
        markerStyle = (try? c.decodeIfPresent(MarkerStyle.self, forKey: .markerStyle)) ?? d.markerStyle
        showRoute = (try? c.decodeIfPresent(Bool.self, forKey: .showRoute)) ?? d.showRoute
        zoomOnSelect = (try? c.decodeIfPresent(Bool.self, forKey: .zoomOnSelect)) ?? d.zoomOnSelect
        selectionZoomKm = (try? c.decodeIfPresent(Double.self, forKey: .selectionZoomKm)) ?? d.selectionZoomKm
        visualSearchEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .visualSearchEnabled)) ?? d.visualSearchEnabled
        autoPlaceCovers = (try? c.decodeIfPresent(Bool.self, forKey: .autoPlaceCovers)) ?? d.autoPlaceCovers
        vlmVariant = (try? c.decodeIfPresent(PostcardVLMVariant.self, forKey: .vlmVariant)) ?? d.vlmVariant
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
        if years.isEmpty && months.isEmpty { return true }
        let bytes = Array(month.utf8)
        guard bytes.count == 7, bytes[4] == 45 else { return false }
        var y = 0
        for i in 0..<4 {
            let b = bytes[i]
            guard b >= 48 && b <= 57 else { return false }
            y = y * 10 + Int(b - 48)
        }
        let m1 = bytes[5], m2 = bytes[6]
        guard m1 >= 48 && m1 <= 57 && m2 >= 48 && m2 <= 57 else { return false }
        let m = Int(m1 - 48) * 10 + Int(m2 - 48)
        return (years.isEmpty || years.contains(y)) && (months.isEmpty || months.contains(m))
    }

    public var isActive: Bool { !years.isEmpty || !months.isEmpty }
}
