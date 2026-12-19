import AppCore
import AppKit
import GalleryFeature
import SwiftUI
import TLEModels

/// Cross-year Place Page aggregating every visit (across months/years) near a spot,
/// with timeline breakdown, aggregate stats, editable visit notes, and media grid.
public struct PlacePageView: View {
    @Environment(AppModel.self) private var model

    public let seedPlace: PlaceSummary
    public let initialMediaKind: MediaKindFilter
    public let initialIncludeInferred: Bool
    public let onShowOnMap: (PlaceSummary) -> Void
    public let onClose: () -> Void
    public let onOpenDetail: (_ mediaID: Int64, _ contextIDs: [Int64], _ sourceTitle: String) -> Void

    @State private var mediaKind: MediaKindFilter
    @State private var includeInferred: Bool
    @State private var selectedVisitID: Int64? // nil = All Visits
    @State private var groupByDay = true

    @State private var allMediaRows: [MediaGridRow] = []
    @State private var aggregateStats = PlaceGPSBreakdown()
    @State private var isLoadingAll = false

    // Single-visit PostcardCollectionView state
    @State private var visitGridMeta = PostcardGridMetadata.empty
    @State private var visitReloadToken = 0
    @State private var selectedMediaID: Int64?
    @State private var activeYear: Int?

    public init(
        seedPlace: PlaceSummary,
        initialMediaKind: MediaKindFilter = .all,
        initialIncludeInferred: Bool = true,
        onShowOnMap: @escaping (PlaceSummary) -> Void = { _ in },
        onClose: @escaping () -> Void = {},
        onOpenDetail: @escaping (_ mediaID: Int64, _ contextIDs: [Int64], _ sourceTitle: String) -> Void
    ) {
        self.seedPlace = seedPlace
        self.initialMediaKind = initialMediaKind
        self.initialIncludeInferred = initialIncludeInferred
        self.onShowOnMap = onShowOnMap
        self.onClose = onClose
        self.onOpenDetail = onOpenDetail
        self._mediaKind = State(initialValue: initialMediaKind)
        self._includeInferred = State(initialValue: initialIncludeInferred)
    }

    /// All visits (month clusters) across years near `seedPlace`.
    private var visits: [PlaceSummary] {
        let matched = model.places.filter { candidate in
            if candidate.id == seedPlace.id { return true }
            if candidate.clusterID == seedPlace.clusterID { return true }
            let km = Self.haversineKm(
                lat1: seedPlace.latitude,
                lon1: seedPlace.longitude,
                lat2: candidate.latitude,
                lon2: candidate.longitude
            )
            if km <= 5.0 { return true }
            if let sName = seedPlace.name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               let cName = candidate.name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !sName.isEmpty, sName == cName, km <= 15.0 {
                return true
            }
            return false
        }
        return matched.sorted { lhs, rhs in
            if lhs.month != rhs.month { return lhs.month > rhs.month }
            return (lhs.firstCaptured ?? "") > (rhs.firstCaptured ?? "")
        }
    }

    private var visitYears: [Int] {
        Array(Set(visits.compactMap { Int($0.month.prefix(4)) })).sorted(by: >)
    }

    private var heroTitle: String {
        if let named = visits.first(where: { !($0.name ?? "").isEmpty })?.name {
            return named
        }
        return String(format: "%.3f, %.3f", seedPlace.latitude, seedPlace.longitude)
    }

    private var heroCountry: String? {
        visits.compactMap(\.country).first(where: { !$0.isEmpty })
    }

    private var heroCoverPath: String? {
        for visit in visits {
            if let path = model.placeCoverPaths[visit.id] {
                return path
            }
        }
        return allMediaRows.first(where: { $0.kind == .photo })?.path
    }

    private var activeVisit: PlaceSummary? {
        guard let selectedVisitID else { return nil }
        return visits.first { $0.id == selectedVisitID }
    }

    private struct PageLoadKey: Equatable {
        let visitIDs: [Int64]
        let selectedVisitID: Int64?
        let mediaKind: MediaKindFilter
        let includeInferred: Bool
    }

    private var loadKey: PageLoadKey {
        PageLoadKey(
            visitIDs: visits.map(\.id),
            selectedVisitID: selectedVisitID,
            mediaKind: mediaKind,
            includeInferred: includeInferred
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            heroHeader
            Divider().overlay(PostcardTheme.hairlineBorder)
            statsStrip
            Divider().overlay(PostcardTheme.hairlineBorder)

            HStack(spacing: 0) {
                timelineSidebar
                    .frame(width: 290)
                Divider().overlay(PostcardTheme.hairlineBorder)
                mediaArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(PostcardTheme.canvasBackground)
        .frame(minWidth: 840, idealWidth: 980, minHeight: 600, idealHeight: 700)
        .task(id: loadKey) {
            await loadPageData()
        }
    }

    // MARK: - Hero Header

    private var heroHeader: some View {
        HStack(spacing: 16) {
            if let cover = heroCoverPath {
                CoverImage(path: cover, pixels: 384)
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1)
                    )
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(PostcardTheme.mutedPillFill)
                    Image(systemName: "mappin.and.ellipse")
                        .font(.title)
                        .foregroundStyle(PostcardTheme.routeAccent)
                }
                .frame(width: 84, height: 84)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(heroTitle)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(PostcardTheme.primaryInk)
                    if let country = heroCountry {
                        Text(country)
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(PostcardTheme.mutedPillFill, in: Capsule())
                            .foregroundStyle(PostcardTheme.secondaryInk)
                    }
                }

                Text(String(format: "%.4f, %.4f · %d %@ across %d %@",
                            seedPlace.latitude,
                            seedPlace.longitude,
                            visits.count,
                            visits.count == 1 ? "visit" : "visits",
                            visitYears.count,
                            visitYears.count == 1 ? "year" : "years"))
                    .font(.callout)
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .monospacedDigit()

                if !visitYears.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(visitYears, id: \.self) { yr in
                            Text(String(yr))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(PostcardPalette.cream.opacity(0.85), in: Capsule())
                                .foregroundStyle(PostcardPalette.night)
                        }
                    }
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Button {
                    onShowOnMap(activeVisit ?? seedPlace)
                    onClose()
                } label: {
                    Label("Show on Map", systemImage: "map")
                }
                .buttonStyle(.bordered)

                Button {
                    let paths = allMediaRows.map(\.path)
                    model.revealInFinder(paths: paths)
                } label: {
                    Label("Reveal All", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .disabled(allMediaRows.isEmpty)

                Button("Done", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .tint(PostcardTheme.routeAccent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .background(PostcardTheme.topBarBackground)
    }

    // MARK: - Stats Strip

    private var statsStrip: some View {
        HStack(spacing: 16) {
            statBadge("Visits", value: "\(visits.count)", icon: "calendar")
            statBadge("Photos", value: "\(aggregateStats.photoCount.formatted())", icon: "photo")
            statBadge("Videos", value: "\(aggregateStats.videoCount.formatted())", icon: "video")
            statBadge("Exact GPS", value: "\(aggregateStats.exactCount.formatted())", icon: "location.fill")
            if aggregateStats.inferredCount > 0 {
                statBadge("Inferred", value: "\(aggregateStats.inferredCount.formatted())", icon: "questionmark.circle", isInferred: true)
            }

            Spacer(minLength: 0)

            Picker("Media", selection: $mediaKind) {
                Text("All").tag(MediaKindFilter.all)
                Text("Photos").tag(MediaKindFilter.photos)
                Text("Videos").tag(MediaKindFilter.videos)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 190)

            Toggle(isOn: $includeInferred) {
                Text("Include inferred")
                    .font(.caption.weight(.medium))
            }
            .toggleStyle(.checkbox)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(PostcardTheme.topBarBackground.opacity(0.65))
    }

    private func statBadge(_ title: String, value: String, icon: String, isInferred: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(isInferred ? PostcardPalette.sunsetOrange : PostcardTheme.routeAccent)
            VStack(alignment: .leading, spacing: 0) {
                Text(value)
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(PostcardTheme.primaryInk)
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(PostcardTheme.secondaryInk)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(PostcardTheme.secondarySurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isInferred ? PostcardPalette.sunsetOrange : PostcardTheme.hairlineBorder,
                    style: isInferred ? StrokeStyle(lineWidth: 1, dash: [3, 2]) : StrokeStyle(lineWidth: 1)
                )
        )
    }

    // MARK: - Timeline Sidebar

    private var timelineSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    selectedVisitID = nil
                } label: {
                    HStack {
                        Label("All Visits", systemImage: "rectangle.stack")
                            .font(.callout.weight(.semibold))
                        Spacer()
                        Text("\(aggregateStats.totalCount.formatted())")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                selectedVisitID == nil ? PostcardPalette.night.opacity(0.15) : PostcardTheme.mutedPillFill,
                                in: Capsule()
                            )
                    }
                    .padding(10)
                    .foregroundStyle(selectedVisitID == nil ? PostcardTheme.activePillInk : PostcardTheme.primaryInk)
                    .background(
                        selectedVisitID == nil ? PostcardTheme.activePillFill : PostcardTheme.cardSurface,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                Text("Visit Timeline")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .padding(.top, 4)

                ForEach(visits, id: \.id) { visit in
                    visitTimelineCard(visit)
                }
            }
            .padding(12)
        }
        .background(PostcardTheme.topBarBackground.opacity(0.4))
    }

    private func visitTimelineCard(_ visit: PlaceSummary) -> some View {
        let isSelected = selectedVisitID == visit.id
        let ann = model.annotation(for: visit.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                selectedVisitID = visit.id
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    if let cover = model.placeCoverPaths[visit.id] {
                        CoverImage(path: cover, pixels: 96)
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.monthTitle(visit.month))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(PostcardTheme.primaryInk)
                        if let name = visit.name, !name.isEmpty {
                            Text(name)
                                .font(.caption)
                                .foregroundStyle(PostcardTheme.secondaryInk)
                                .lineLimit(1)
                        }
                        Text("\(visit.photoCount) photos · \(visit.videoCount) videos")
                            .font(.caption2)
                            .foregroundStyle(PostcardTheme.secondaryInk)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(PostcardTheme.secondaryInk)
                }
            }
            .buttonStyle(.plain)

            NoteField(
                text: ann?.note,
                placeholder: "Note for \(Self.monthTitle(visit.month))…",
                hints: [visit.name, visit.country].compactMap { $0 }
            ) { note in
                model.setPlaceNote(visit, note)
            }
            .id(visit.id)
            .font(.caption)
        }
        .padding(10)
        .background(
            isSelected ? PostcardTheme.activePillFill.opacity(0.22) : PostcardTheme.cardSurface,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? PostcardTheme.activePillFill : PostcardTheme.hairlineBorder, lineWidth: isSelected ? 1.5 : 1)
        )
    }

    // MARK: - Media Area

    @ViewBuilder
    private var mediaArea: some View {
        if let visit = activeVisit {
            VStack(spacing: 0) {
                HStack {
                    Text("\(Self.monthTitle(visit.month)) · \(visitGridMeta.totalCount.formatted()) items")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(PostcardTheme.primaryInk)
                    Spacer()
                    Toggle(isOn: $groupByDay) {
                        Label("Group by day", systemImage: "calendar.day.timeline.left")
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(PostcardTheme.topBarBackground.opacity(0.5))

                Divider().overlay(PostcardTheme.hairlineBorder)

                if visitGridMeta.totalCount == 0 {
                    ContentUnavailableView("No Matching Media", systemImage: "photo")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let filter = MediaGridFilter(
                        kind: mediaKind,
                        includeHidden: false,
                        gpsFilter: includeInferred ? .all : .realOnly,
                        placeID: visit.id
                    )
                    PostcardCollectionView(
                        model: model,
                        filter: filter,
                        sort: .newestFirst,
                        groupByDay: groupByDay,
                        thumbnailSide: 128,
                        totalCount: visitGridMeta.totalCount,
                        yearOffsets: visitGridMeta.yearOffsets,
                        reloadToken: visitReloadToken,
                        jumpRequest: nil,
                        selectedMediaID: $selectedMediaID,
                        activeYear: $activeYear,
                        onOpenDetail: { mediaID, contextIDs in
                            onOpenDetail(mediaID, contextIDs, heroTitle)
                        }
                    )
                }
            }
        } else {
            allVisitsGrid
        }
    }

    @ViewBuilder
    private var allVisitsGrid: some View {
        if isLoadingAll && allMediaRows.isEmpty {
            ProgressView("Loading visits…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if allMediaRows.isEmpty {
            ContentUnavailableView(
                "No Matching Media",
                systemImage: "photo.on.rectangle",
                description: Text("Try toggling Include inferred or switching the All / Photos / Videos filter.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let grouped = groupedByYear(allMediaRows)
            let contextIDs = allMediaRows.map(\.id)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16, pinnedViews: .sectionHeaders) {
                    ForEach(grouped, id: \.yearTitle) { section in
                        Section {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 156), spacing: 8)], spacing: 8) {
                                ForEach(section.rows, id: \.id) { row in
                                    PlacePageMediaCell(
                                        row: row,
                                        isSelected: selectedMediaID == row.id
                                    )
                                    .onTapGesture(count: 2) {
                                        selectedMediaID = row.id
                                        onOpenDetail(row.id, contextIDs, heroTitle)
                                    }
                                    .onTapGesture {
                                        selectedMediaID = row.id
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                        } header: {
                            HStack {
                                Text(section.yearTitle)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(PostcardTheme.primaryInk)
                                Text("\(section.rows.count)")
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(PostcardTheme.secondaryInk)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(PostcardTheme.topBarBackground.opacity(0.95))
                        }
                    }
                }
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: - Data Loading

    private func loadPageData() async {
        let visitIDs = visits.map(\.id)
        let aggFilter = MediaGridFilter(
            kind: mediaKind,
            includeHidden: false,
            gpsFilter: includeInferred ? .all : .realOnly
        )
        isLoadingAll = true
        async let statsTask = model.loadDrawerStats(placeIDs: visitIDs, filter: aggFilter)
        async let rowsTask = model.loadCrossYearMedia(
            placeIDs: visitIDs,
            kind: mediaKind,
            includeInferred: includeInferred,
            limit: 2000
        )

        if let activeVisit {
            let visitFilter = MediaGridFilter(
                kind: mediaKind,
                includeHidden: false,
                gpsFilter: includeInferred ? .all : .realOnly,
                placeID: activeVisit.id
            )
            async let metaTask = model.loadGridMetadata(filter: visitFilter, sort: .newestFirst)
            let (stats, rows, meta) = await (statsTask, rowsTask, metaTask)
            guard !Task.isCancelled else { return }
            aggregateStats = stats
            allMediaRows = rows
            visitGridMeta = meta
            visitReloadToken &+= 1
            isLoadingAll = false
        } else {
            let (stats, rows) = await (statsTask, rowsTask)
            guard !Task.isCancelled else { return }
            aggregateStats = stats
            allMediaRows = rows
            isLoadingAll = false
        }
    }

    private func groupedByYear(_ rows: [MediaGridRow]) -> [(yearTitle: String, rows: [MediaGridRow])] {
        var order: [String] = []
        var dict: [String: [MediaGridRow]] = [:]
        for row in rows {
            let key: String
            if let c = row.capturedLocal, c.count >= 4 {
                key = String(c.prefix(4))
            } else {
                key = "Undated"
            }
            if dict[key] == nil { order.append(key) }
            dict[key, default: []].append(row)
        }
        return order.map { ($0, dict[$0] ?? []) }
    }

    // MARK: - Formatting & Math

    private static let gmtCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .gmt
        return c
    }()

    private static func monthTitle(_ month: String) -> String {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2,
              let date = gmtCalendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1)) else {
            return month
        }
        return date.formatted(Date.FormatStyle(timeZone: .gmt).month(.wide).year())
    }

    private static func haversineKm(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let r = 6371.0088
        let p1 = lat1 * .pi / 180
        let p2 = lat2 * .pi / 180
        let dp = p2 - p1
        let dl = (lon2 - lon1) * .pi / 180
        let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }
}

private struct PlacePageMediaCell: View {
    let row: MediaGridRow
    let isSelected: Bool

    @State private var image: NSImage?
    @State private var isOffline = false

    var body: some View {
        // Square base sets the size; content sits in an overlay so a fill-scaled landscape
        // image can't widen the cell past its grid column.
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(PostcardTheme.secondarySurface)
            .overlay {
            if isOffline {
                VStack(spacing: 4) {
                    Image(systemName: row.kind == .video ? "film" : "photo")
                        .foregroundStyle(PostcardTheme.secondaryInk)
                    Text("Offline")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(PostcardTheme.mutedPillFill, in: Capsule())
                        .foregroundStyle(PostcardTheme.primaryInk)
                }
            } else if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .allowsHitTesting(false)
            } else {
                Image(systemName: row.kind == .video ? "film" : "photo")
                    .foregroundStyle(PostcardTheme.secondaryInk)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            if row.kind == .video && !isOffline {
                HStack(spacing: 3) {
                    Image(systemName: "play.fill").font(.system(size: 8, weight: .bold))
                    Text(durationString(row.durationSec) ?? "Video")
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.black.opacity(0.68), in: Capsule())
                .padding(5)
            }
        }
        .overlay(alignment: .topTrailing) {
            if row.gpsSource == .inferred && !row.locationOverridden {
                Text("?")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(PostcardPalette.night)
                    .frame(width: 19, height: 19)
                    .background(PostcardPalette.sunsetOrange, in: Circle())
                    .overlay(Circle().strokeBorder(PostcardPalette.night.opacity(0.25), lineWidth: 0.75))
                    .padding(5)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isSelected ? PostcardPalette.sunsetOrange : PostcardTheme.hairlineBorder,
                    lineWidth: isSelected ? 2.5 : 1
                )
        )
        .task(id: row.id) {
            let path = row.path
            let size = row.size
            if let hit = ThumbnailLoader.shared.cachedImage(path: path, size: size, pixels: 256) {
                image = hit
                isOffline = false
                return
            }
            let online = await Task.detached(priority: .utility) {
                FileManager.default.fileExists(atPath: path)
            }.value
            guard !Task.isCancelled else { return }
            if !online {
                isOffline = true
                return
            }
            isOffline = false
            image = await ThumbnailLoader.shared.thumbnail(path: path, size: size, pixels: 256)?.image
        }
    }

    private func durationString(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        let total = Int(seconds.rounded())
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
