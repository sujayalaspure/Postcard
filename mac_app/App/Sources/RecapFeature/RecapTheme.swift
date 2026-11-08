// Poster themes and aspect ratios.

import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// Colours and appearance of a poster. The map is drawn light or dark to match.
struct PosterTheme: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isDark: Bool
    let backgroundHex: [UInt32]
    let inkHex: UInt32
    let accentHex: UInt32
    /// Colour of the map card when no tiles are available.
    let mapFallbackHex: UInt32
    /// Opacity of the secondary text (labels, captions).
    let secondaryOpacity: Double

    var background: [Color] { backgroundHex.map { Color(hex: $0) } }
    var ink: Color { Color(hex: inkHex) }
    var secondary: Color { Color(hex: inkHex, opacity: secondaryOpacity) }
    var accent: Color { Color(hex: accentHex) }
    var rule: Color { Color(hex: inkHex, opacity: 0.16) }
    var track: Color { Color(hex: inkHex, opacity: 0.10) }

    static let paper = PosterTheme(
        id: "paper", name: "Light paper", isDark: false,
        backgroundHex: [0xF7F2E8, 0xEFE7D6], inkHex: 0x1F1B16, accentHex: 0xD9552B,
        mapFallbackHex: 0xE4E0D6, secondaryOpacity: 0.58)

    static let night = PosterTheme(
        id: "night", name: "Dark night", isDark: true,
        backgroundHex: [0x0B1020, 0x1B2347], inkHex: 0xF4F1EA, accentHex: 0xFFB454,
        mapFallbackHex: 0x1C2233, secondaryOpacity: 0.62)

    static let sunset = PosterTheme(
        id: "sunset", name: "Sunset", isDark: false,
        backgroundHex: [0xFFB36B, 0xF0586F, 0x5A3A8F], inkHex: 0xFFFFFF, accentHex: 0xFFE9A8,
        mapFallbackHex: 0xEFE4DA, secondaryOpacity: 0.78)

    static let all: [PosterTheme] = [.paper, .night, .sunset]
}

/// Distinct route colours (the same ones as the in-app map), cycled by trip order.
enum RecapPalette {
    static let routeHex: [UInt32] = [
        0xED5C33, 0x8C45D9, 0x0D998C, 0xE63380, 0xF29E1A, 0x3373E6, 0x59A633, 0xBF5933,
    ]
    static func color(_ index: Int) -> Color { Color(hex: routeHex[index % routeHex.count]) }
}

enum PosterAspect: String, CaseIterable, Identifiable, Hashable, Sendable {
    case portrait, square, story

    var id: String { rawValue }

    var label: String {
        switch self {
        case .portrait: "Portrait 3:4"
        case .square: "Square 1:1"
        case .story: "Story 9:16"
        }
    }

    /// Logical canvas in points. Export scales this up to 2400 px on the long side.
    var canvas: CGSize {
        switch self {
        case .portrait: CGSize(width: 900, height: 1200)
        case .square: CGSize(width: 1000, height: 1000)
        case .story: CGSize(width: 750, height: 1333)
        }
    }

    /// Side-by-side (map left, details right) instead of a vertical stack.
    var isSplit: Bool { self == .square }

    var margin: CGFloat { self == .portrait ? 56 : (self == .square ? 48 : 52) }
    var gap: CGFloat { 22 }

    /// Size of the map card in points; the map snapshot is rendered at exactly this size.
    var mapSize: CGSize {
        switch self {
        case .portrait: CGSize(width: 788, height: 380)
        case .square: CGSize(width: 430, height: 770)
        case .story: CGSize(width: 646, height: 470)
        }
    }

    var headerHeight: CGFloat { self == .portrait ? 140 : (self == .story ? 150 : 110) }
    var statsHeight: CGFloat { self == .story ? 150 : 140 }
    var statValueSize: CGFloat { self == .portrait ? 40 : (self == .story ? 36 : 30) }
}
