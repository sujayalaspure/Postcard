// The poster itself: a fixed-size SwiftUI view (points), shown scaled in the sheet and rendered
// at full size by ImageRenderer. It never contains a live Map; the map is a pre-drawn image.

import SwiftUI

struct PosterContent {
    var year: Int
    var title: String
    var subtitle: String
    var data: PosterData?
    var theme: PosterTheme
    var aspect: PosterAspect
    var showMosaic: Bool
    var mapImage: CGImage?
    /// Thumbnails for the mosaic; nil entries are placeholders still loading.
    var photos: [CGImage?]
}

struct PosterView: View {
    let content: PosterContent

    private var theme: PosterTheme { content.theme }
    private var aspect: PosterAspect { content.aspect }
    private var data: PosterData { content.data ?? PosterData.build(year: content.year, places: [], summary: nil, trips: [], tripNames: [:]) }
    private var hasPhotos: Bool { content.showMosaic && !content.photos.isEmpty }

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: theme.background, startPoint: .top, endPoint: .bottom)
            Text(String(content.year))
                .font(.system(size: aspect.canvas.width * 0.62, weight: .black, design: .rounded))
                .foregroundStyle(theme.ink.opacity(theme.isDark ? 0.035 : 0.045))
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .frame(width: aspect.canvas.width, height: aspect.canvas.height, alignment: .bottomTrailing)
                .offset(x: 40, y: 80)
            Group {
                if aspect.isSplit { splitBody } else { stackBody }
            }
            .padding(aspect.margin)
        }
        .frame(width: aspect.canvas.width, height: aspect.canvas.height)
        .foregroundStyle(theme.ink)
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .clipped()
    }

    // MARK: Layouts

    private var stackBody: some View {
        VStack(alignment: .leading, spacing: aspect.gap) {
            header.frame(height: aspect.headerHeight, alignment: .topLeading)
            mapCard
            stats.frame(height: aspect.statsHeight)
            months.frame(height: 84)
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 14) {
                    topPlaces
                    if hasPhotos && aspect == .story && !data.topTrips.isEmpty { topTrips(limit: 2) }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                if hasPhotos {
                    GeometryReader { g in MosaicView(images: content.photos, size: g.size, theme: theme) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    topTrips(limit: 5).frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var splitBody: some View {
        VStack(alignment: .leading, spacing: aspect.gap) {
            header.frame(height: aspect.headerHeight, alignment: .topLeading)
            HStack(alignment: .top, spacing: 32) {
                mapCard
                VStack(alignment: .leading, spacing: 20) {
                    stats.frame(height: 150)
                    months.frame(height: 84)
                    topPlaces
                    if hasPhotos {
                        GeometryReader { g in MosaicView(images: content.photos, size: g.size, theme: theme) }
                            .frame(maxHeight: .infinity)
                    } else {
                        topTrips(limit: 4)
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("TRAVEL RECAP")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .tracking(3.2)
                    .foregroundStyle(theme.secondary)
                Spacer()
                Text(String(content.year))
                    .font(.system(size: 20, weight: .heavy, design: .rounded))
                    .foregroundStyle(theme.accent)
            }
            Text(content.title)
                .font(.system(size: aspect == .portrait ? 62 : (aspect == .story ? 56 : 54), weight: .bold, design: .serif))
                .lineLimit(1)
                .minimumScaleFactor(0.35)
            if !content.subtitle.isEmpty {
                Text(content.subtitle)
                    .font(.system(size: 22, weight: .medium, design: .rounded))
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
        }
    }

    private var mapCard: some View {
        let size = aspect.mapSize
        return ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(hex: theme.mapFallbackHex))
            if let image = content.mapImage {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
            }
            if data.isEmpty {
                Text("No located photos in \(String(content.year))")
                    .font(.system(size: 20, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.black.opacity(0.55))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(theme.ink.opacity(0.12), lineWidth: 1))
    }

    private var stats: some View {
        let d = data
        let country: (String, String) = {
            if d.countries.count >= 2 { return (RecapFormat.count(d.countries.count), "COUNTRIES") }
            if let only = d.countries.first { return (only, "COUNTRY") }
            return (RecapFormat.count(d.distinctPlaceNames), "NAMED PLACES")
        }()
        let items: [(String, String)] = [
            (RecapFormat.count(d.placeCount), "PLACES"),
            (RecapFormat.count(d.trips.count), "TRIPS"),
            (RecapFormat.km(d.kmTravelled), "KILOMETRES"),
            country,
            (d.busiestMonth.map(RecapFormat.monthName) ?? "–", "BUSIEST MONTH"),
            (RecapFormat.count(d.photoCount), "PHOTOS"),
            (RecapFormat.count(d.videoCount), "VIDEOS"),
            ("\(d.activeMonths)", "ACTIVE MONTHS"),
        ]
        return VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(0..<4, id: \.self) { StatCell(value: items[$0].0, label: items[$0].1, size: aspect.statValueSize, theme: theme) }
            }
            HStack(alignment: .top, spacing: 12) {
                ForEach(4..<8, id: \.self) { StatCell(value: items[$0].0, label: items[$0].1, size: aspect.statValueSize, theme: theme) }
            }
        }
    }

    private var months: some View {
        let counts = data.monthCounts
        let maxCount = max(1, counts.max() ?? 1)
        return VStack(alignment: .leading, spacing: 6) {
            SectionHeader(text: "MEDIA BY MONTH", theme: theme)
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(0..<12, id: \.self) { i in
                    VStack(spacing: 4) {
                        ZStack(alignment: .bottom) {
                            Capsule().fill(theme.track).frame(height: 36)
                            if counts[i] > 0 {
                                Capsule()
                                    .fill(data.busiestMonth == i + 1 ? theme.accent : theme.ink.opacity(0.55))
                                    .frame(height: max(5, 36 * CGFloat(counts[i]) / CGFloat(maxCount)))
                            }
                        }
                        Text(RecapFormat.monthInitial(i + 1))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(theme.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var topPlaces: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(text: "TOP PLACES", theme: theme)
            if data.topPlaces.isEmpty {
                Text("–").foregroundStyle(theme.secondary)
            }
            let maxCount = max(1, data.topPlaces.first?.count ?? 1)
            ForEach(Array(data.topPlaces.enumerated()), id: \.element.id) { i, place in
                ZStack(alignment: .leading) {
                    GeometryReader { g in
                        Capsule().fill(theme.accent.opacity(0.18))
                            .frame(width: max(24, g.size.width * CGFloat(place.count) / CGFloat(maxCount)))
                    }
                    HStack(spacing: 8) {
                        Text("\(i + 1)")
                            .font(.system(size: 13, weight: .heavy, design: .rounded))
                            .foregroundStyle(theme.accent)
                            .frame(width: 14)
                        Text(place.name)
                            .font(.system(size: 16, weight: .medium, design: .rounded))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(RecapFormat.count(place.count))
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 8)
                }
                .frame(height: 26)
            }
        }
    }

    private func topTrips(limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(text: "TOP TRIPS", theme: theme)
            if data.topTrips.isEmpty {
                Text("No multi-stop trips this year")
                    .font(.system(size: 14, weight: .regular, design: .rounded))
                    .foregroundStyle(theme.secondary)
            }
            ForEach(Array(data.topTrips.prefix(limit).enumerated()), id: \.element.id) { _, trip in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(RecapPalette.color(tripColorIndex(trip.id))).frame(width: 9, height: 9)
                        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(trip.title).font(.system(size: 16, weight: .medium, design: .rounded)).lineLimit(1)
                        if let sub = trip.subtitle {
                            Text(sub).font(.system(size: 12, weight: .regular, design: .rounded))
                                .foregroundStyle(theme.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    Text("\(RecapFormat.km(trip.km)) km")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                .frame(minHeight: 26)
            }
        }
    }

    private func tripColorIndex(_ id: String) -> Int {
        data.trips.first { $0.id == id }?.colorIndex ?? 0
    }
}

private struct SectionHeader: View {
    let text: String
    let theme: PosterTheme
    var body: some View {
        HStack(spacing: 10) {
            Text(text)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .tracking(2.4)
                .foregroundStyle(theme.secondary)
                .fixedSize()
            Rectangle().fill(theme.rule).frame(height: 1)
        }
    }
}

private struct StatCell: View {
    let value: String
    let label: String
    let size: CGFloat
    let theme: PosterTheme
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: size, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
            Text(label)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .tracking(1.8)
                .foregroundStyle(theme.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A grid of 1, 2, 3, 4, 6 or 9 photos filling `size`; entries without an image are placeholders.
struct MosaicView: View {
    let images: [CGImage?]
    let size: CGSize
    let theme: PosterTheme

    private static func layout(_ n: Int) -> (count: Int, cols: Int, rows: Int) {
        switch n {
        case ...1: return (1, 1, 1)
        case 2: return (2, 2, 1)
        case 3: return (3, 3, 1)
        case 4, 5: return (4, 2, 2)
        case 6, 7, 8: return (6, 3, 2)
        default: return (9, 3, 3)
        }
    }

    var body: some View {
        let l = Self.layout(images.count)
        let gap: CGFloat = 6
        let cw = max(1, (size.width - gap * CGFloat(l.cols - 1)) / CGFloat(l.cols))
        let ch = max(1, (size.height - gap * CGFloat(l.rows - 1)) / CGFloat(l.rows))
        VStack(spacing: gap) {
            ForEach(0..<l.rows, id: \.self) { row in
                HStack(spacing: gap) {
                    ForEach(0..<l.cols, id: \.self) { col in
                        cell(images[row * l.cols + col]).frame(width: cw, height: ch)
                    }
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func cell(_ image: CGImage?) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(theme.track)
            .overlay {
                if let image {
                    GeometryReader { g in
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: g.size.width, height: g.size.height)
                            .clipped()
                    }
                } else {
                    Image(systemName: "photo").font(.system(size: 18)).foregroundStyle(theme.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
