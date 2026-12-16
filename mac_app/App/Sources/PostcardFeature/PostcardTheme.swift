import AppKit
import SwiftUI

/// Postcard's seven-color palette from the sunset mountain-road identity.
public enum PostcardPalette {
    public static let nightHex: UInt32 = 0x2B2545
    public static let offWhiteHex: UInt32 = 0xFFF8EC
    public static let sunsetOrangeHex: UInt32 = 0xF9B572
    public static let creamHex: UInt32 = 0xFFF0CC
    public static let clayHex: UInt32 = 0xC9705A
    public static let roseHex: UInt32 = 0xA9505A
    public static let plumHex: UInt32 = 0x5B3A5E

    /// Deep brand accent, dark header highlights, icon backdrop (`#2B2545`).
    public static let night = Color(postcardHex: nightHex)
    /// Warm light-mode card surfaces and photo print borders (`#FFF8EC`).
    public static let offWhite = Color(postcardHex: offWhiteHex)
    /// Primary warm highlight, inferred-location `?` badges, dashed GPS ring (`#F9B572`).
    public static let sunsetOrange = Color(postcardHex: sunsetOrangeHex)
    /// Soft warm badge fills and subtle active selection tints (`#FFF0CC`).
    public static let cream = Color(postcardHex: creamHex)
    /// Secondary route accents, trip markers, alert highlights (`#C9705A`).
    public static let clay = Color(postcardHex: clayHex)
    /// Favourite heart accent and warm chart/stat series (`#A9505A`).
    public static let rose = Color(postcardHex: roseHex)
    /// Muted pill backgrounds and secondary dark-mode surfaces (`#5B3A5E`).
    public static let plum = Color(postcardHex: plumHex)

    public static let nsNight = NSColor(postcardHex: nightHex)
    public static let nsOffWhite = NSColor(postcardHex: offWhiteHex)
    public static let nsSunsetOrange = NSColor(postcardHex: sunsetOrangeHex)
    public static let nsCream = NSColor(postcardHex: creamHex)
    public static let nsClay = NSColor(postcardHex: clayHex)
    public static let nsRose = NSColor(postcardHex: roseHex)
    public static let nsPlum = NSColor(postcardHex: plumHex)
}

/// Semantic macOS light/dark adaptive colors built on top of `PostcardPalette`.
public enum PostcardTheme {
    private static let darkCanvasHex: UInt32 = 0x1D1830
    private static let darkElevatedHex: UInt32 = 0x352D54

    public static let nsCanvasBackground = NSColor.postcardAdaptive(
        light: PostcardPalette.nsOffWhite,
        dark: NSColor(postcardHex: darkCanvasHex)
    )
    public static let nsTopBarBackground = NSColor.postcardAdaptive(
        light: PostcardPalette.nsOffWhite,
        dark: PostcardPalette.nsNight
    )
    public static let nsCardSurface = NSColor.postcardAdaptive(
        light: .white,
        dark: PostcardPalette.nsNight
    )
    public static let nsSecondarySurface = NSColor.postcardAdaptive(
        light: PostcardPalette.nsCream,
        dark: NSColor(postcardHex: darkElevatedHex)
    )
    public static let nsMutedPillFill = NSColor.postcardAdaptive(
        light: PostcardPalette.nsCream,
        dark: PostcardPalette.nsPlum
    )
    public static let nsPrimaryInk = NSColor.postcardAdaptive(
        light: PostcardPalette.nsNight,
        dark: PostcardPalette.nsOffWhite
    )
    public static let nsSecondaryInk = NSColor.postcardAdaptive(
        light: PostcardPalette.nsPlum.withAlphaComponent(0.85),
        dark: PostcardPalette.nsCream.withAlphaComponent(0.78)
    )
    public static let nsHairlineBorder = NSColor.postcardAdaptive(
        light: PostcardPalette.nsNight.withAlphaComponent(0.12),
        dark: PostcardPalette.nsOffWhite.withAlphaComponent(0.14)
    )

    public static let canvasBackground = Color(nsColor: nsCanvasBackground)
    public static let topBarBackground = Color(nsColor: nsTopBarBackground)
    public static let cardSurface = Color(nsColor: nsCardSurface)
    public static let secondarySurface = Color(nsColor: nsSecondarySurface)
    public static let mutedPillFill = Color(nsColor: nsMutedPillFill)

    public static let activePillFill = PostcardPalette.sunsetOrange
    public static let activePillInk = PostcardPalette.night
    public static let inferredAccent = PostcardPalette.sunsetOrange
    public static let routeAccent = PostcardPalette.clay
    public static let favoriteAccent = PostcardPalette.rose
    public static let plumAccent = PostcardPalette.plum

    public static let primaryInk = Color(nsColor: nsPrimaryInk)
    public static let secondaryInk = Color(nsColor: nsSecondaryInk)
    public static let hairlineBorder = Color(nsColor: nsHairlineBorder)
}

extension Color {
    init(postcardHex hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

extension NSColor {
    convenience init(postcardHex hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    static func postcardAdaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        }
    }
}
