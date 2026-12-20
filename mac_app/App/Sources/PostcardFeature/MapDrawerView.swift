import AppCore
import AppKit
import GalleryFeature
import SwiftUI
import TLEModels

public enum MapDrawerTarget: Equatable, Sendable {
    case place(PlaceSummary)
    case cluster(places: [PlaceSummary], label: String?)
    case zone(MapZoneBounds, places: [PlaceSummary])

    public var places: [PlaceSummary] {
        switch self {
        case .place(let place): return [place]
        case .cluster(let places, _): return places
        case .zone(_, let places): return places
        }
    }

    public var placeIDs: [Int64] {
        places.map(\.id)
    }

    public var isZone: Bool {
        if case .zone = self { return true }
        return false
    }

    public var targetKey: String {
        switch self {
        case .place(let p):
            return "place:\(p.id)"
        case .cluster(let places, _):
            return "cluster:" + places.map { String($0.id) }.joined(separator: ",")
        case .zone(let b, let places):
            return "zone:\(b.minLat):\(b.maxLat):\(b.minLon):\(b.maxLon):" + places.map { String($0.id) }.joined(separator: ",")
        }
    }
}

/// Synced right-hand drawer when clicking a cluster, place, or zone on `PostcardMKMapView`.
/// Reuses `PostcardCollectionView` (`Tab` Quick Look + `onOpenDetail`) and preserves V1
/// `PlaceHeader` editing (manual rename, `NoteField` with `SpeechDictation`, and manual/auto cover picker).
public struct MapDrawerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var placePillNamespace

    public let target: MapDrawerTarget
    public let mediaKind: MediaKindFilter
    public let includeInferred: Bool
    @Binding public var selectedMediaID: Int64?
    public let onClose: () -> Void
    public let onClearZone: (() -> Void)?
    public let onOpenPlacePage: (PlaceSummary) -> Void
    public let onOpenDetail: (_ mediaID: Int64, _ contextIDs: [Int64], _ sourceTitle: String) -> Void

    @State private var activePlaceID: Int64?
    @State private var groupByDay = true
    @State private var sort: MediaGridSort = .newestFirst
    @State private var totalStats = PlaceGPSBreakdown()
    @State private var gridMetadata = PostcardGridMetadata.empty
    @State private var activeYear: Int?
    @State private var reloadToken = 0

    // PlaceHeader editing state
    @State private var isEditingName = false
    @State private var nameDraft = ""
    @FocusState private var nameFocused: Bool
    @State private var showCoverPicker = false
    @State private var candidatePhotos: [MediaGridRow] = []
    @State private var offlineCount = 0

    public init(
        target: MapDrawerTarget,
        mediaKind: MediaKindFilter,
        includeInferred: Bool,
        selectedMediaID: Binding<Int64?>,
        onClose: @escaping () -> Void,
        onClearZone: (() -> Void)? = nil,
        onOpenPlacePage: @escaping (PlaceSummary) -> Void,
        onOpenDetail: @escaping (_ mediaID: Int64, _ contextIDs: [Int64], _ sourceTitle: String) -> Void
    ) {
        self.target = target
        self.mediaKind = mediaKind
        self.includeInferred = includeInferred
        self._selectedMediaID = selectedMediaID
        self.onClose = onClose
        self.onClearZone = onClearZone
        self.onOpenPlacePage = onOpenPlacePage
        self.onOpenDetail = onOpenDetail
    }

    private var places: [PlaceSummary] {
        target.places
    }

    private var activePlace: PlaceSummary? {
        let resolvedID = activePlaceID ?? places.first?.id
        guard let resolvedID else { return nil }
        return model.places.first(where: { $0.id == resolvedID })
            ?? places.first(where: { $0.id == resolvedID })
            ?? places.first
    }

    private var activePlaceFilter: MediaGridFilter? {
        guard let activePlace else { return nil }
        return model.makeMediaGridFilter(
            kind: mediaKind,
            includeHidden: false,
            gpsFilter: includeInferred ? .all : .realOnly,
            placeID: activePlace.id,
            query: nil
        )
    }

    private var aggregateFilter: MediaGridFilter {
        model.makeMediaGridFilter(
            kind: mediaKind,
            includeHidden: false,
            gpsFilter: includeInferred ? .all : .realOnly,
            placeID: nil,
            query: nil
        )
    }

    private struct DrawerLoadKey: Equatable {
        let targetKey: String
        let activePlaceID: Int64?
        let years: Set<Int>
        let months: Set<Int>
        let kind: MediaKindFilter
        let includeInferred: Bool
        let sort: MediaGridSort
        let totalMedia: Int
    }

    private var loadKey: DrawerLoadKey {
        DrawerLoadKey(
            targetKey: target.targetKey,
            activePlaceID: activePlace?.id,
            years: model.filter.years,
            months: model.filter.months,
            kind: mediaKind,
            includeInferred: includeInferred,
            sort: sort,
            totalMedia: model.libraryStatus?.totalMedia ?? 0
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            if places.count > 1 {
                clusterPlaceStrip
                Divider().overlay(PostcardTheme.hairlineBorder)
            }

            if let place = activePlace {
                placeHeaderSection(place)
                Divider().overlay(PostcardTheme.hairlineBorder)
                drawerControlsBar(place)
                Divider().overlay(PostcardTheme.hairlineBorder)
                drawerGridBody(place)
            } else {
                ContentUnavailableView {
                    Label(
                        target.isZone ? "No Items in Zone" : "No Location Selected",
                        systemImage: target.isZone ? "rectangle.dashed" : "mappin.slash"
                    )
                } description: {
                    Text(target.isZone
                        ? "Try dragging a wider rectangle or adjusting the Year / Month or inferred filters."
                        : "Select a place, cluster, or zone on the map to inspect its photos and videos.")
                } actions: {
                    if let onClearZone, target.isZone {
                        Button("Clear Zone", action: onClearZone)
                            .buttonStyle(.borderedProminent)
                            .tint(PostcardTheme.routeAccent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(PostcardTheme.canvasBackground)
        .onChange(of: target.targetKey) { _, _ in
            isEditingName = false
            activePlaceID = target.places.first?.id
        }
        .task(id: loadKey) {
            await reloadDrawerData()
        }
    }

    // MARK: - Summary Banner ("N items here" + Exact vs Inferred)

    private var summaryBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(itemsHereHeadline)
                    .font(.headline)
                    .foregroundStyle(PostcardTheme.primaryInk)
                    .monospacedDigit()
                    .contentTransition(.numericText())

                Spacer(minLength: 0)

                if target.isZone, let onClearZone {
                    Button("Clear Zone", action: onClearZone)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(PostcardTheme.secondaryInk)
                }
                .buttonStyle(.plain)
                .help("Close drawer")
            }

            HStack(spacing: 6) {
                if totalStats.exactCount > 0 {
                    Label("\(totalStats.exactCount.formatted()) exact GPS", systemImage: "location.fill")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(PostcardTheme.mutedPillFill, in: Capsule())
                        .foregroundStyle(PostcardTheme.primaryInk)
                }
                if totalStats.inferredCount > 0 {
                    HStack(spacing: 4) {
                        Text("?")
                            .font(.system(size: 10, weight: .heavy))
                            .foregroundStyle(PostcardPalette.night)
                            .frame(width: 14, height: 14)
                            .background(PostcardPalette.sunsetOrange, in: Circle())
                        Text("\(totalStats.inferredCount.formatted()) inferred")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(PostcardTheme.primaryInk)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(PostcardPalette.sunsetOrange.opacity(0.22), in: Capsule())
                    .overlay(Capsule().strokeBorder(PostcardPalette.sunsetOrange, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                }
                if places.count > 1 {
                    Text("· \(places.count) places")
                        .font(.caption)
                        .foregroundStyle(PostcardTheme.secondaryInk)
                        .monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(PostcardTheme.topBarBackground)
    }

    private var itemsHereHeadline: String {
        let count = totalStats.totalCount > 0
            ? totalStats.totalCount
            : places.reduce(0) { $0 + $1.mediaCount }
        return count == 1 ? "1 item here" : "\(count.formatted()) items here"
    }

    // MARK: - Cluster / Zone Place Switcher

    private var clusterPlaceStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(places, id: \.id) { place in
                    let isActive = activePlace?.id == place.id
                    let title = (place.name?.isEmpty == false ? place.name! : "Unnamed")
                    Button {
                        isEditingName = false
                        withAnimation(PostcardMotion.control(reduceMotion)) {
                            activePlaceID = place.id
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(title)
                                .lineLimit(1)
                            Text("· \(place.mediaCount)")
                                .monospacedDigit()
                                .opacity(0.8)
                        }
                        .font(.caption.weight(isActive ? .semibold : .regular))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .foregroundStyle(isActive ? PostcardTheme.activePillInk : PostcardTheme.primaryInk)
                        .background {
                            if isActive {
                                Capsule()
                                    .fill(PostcardTheme.activePillFill)
                                    .matchedGeometryEffect(id: "drawer-place-pill", in: placePillNamespace)
                            } else {
                                Capsule()
                                    .fill(PostcardTheme.secondarySurface)
                            }
                        }
                        .overlay(Capsule().strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(PostcardTheme.topBarBackground.opacity(0.6))
    }

    // MARK: - V1 PlaceHeader Editing Section

    @ViewBuilder
    private func placeHeaderSection(_ place: PlaceSummary) -> some View {
        let ann = model.annotation(for: place.id)
        VStack(alignment: .leading, spacing: 8) {
            if let cover = ann?.coverPath {
                ZStack {
                    CoverImage(path: cover, pixels: 768)
                        .frame(height: 132)
                        .frame(maxWidth: .infinity)
                        .allowsHitTesting(false)
                }
                .frame(height: 132)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topLeading) {
                        HStack(spacing: 4) {
                            Text(ann?.coverSource == .auto ? "Auto cover" : "Cover")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                        .padding(6)
                    }
                    .overlay(alignment: .topTrailing) {
                        HStack(spacing: 4) {
                            coverPickerButton(place)
                            Button(action: onClose) {
                                Image(systemName: "sidebar.right")
                                    .font(.caption.weight(.semibold))
                                    .padding(6)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help("Close sidebar")
                        }
                        .padding(6)
                    }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                placeTitleEditor(place)
                Spacer(minLength: 0)
                if ann?.coverPath == nil {
                    coverPickerButton(place)
                    Button(action: onClose) {
                        Image(systemName: "sidebar.right")
                            .font(.callout)
                            .foregroundStyle(PostcardTheme.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help("Close sidebar")
                }
                if let trip = model.trips.last(where: { $0.placeIDs.contains(place.id) }),
                   model.selectedTripID != trip.id {
                    Button {
                        model.focusTrip(trip)
                    } label: {
                        Label("Trip", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Show \(trip.name ?? "this trip") on the map")
                }
                Button {
                    onOpenPlacePage(place)
                } label: {
                    Label("Place Page", systemImage: "clock.arrow.circlepath")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Open cross-year Place Page for all visits near this spot")
            }

            HStack(spacing: 6) {
                if let country = place.country, !country.isEmpty {
                    Text(country)
                    Text("·")
                }
                Text(placeMonthLabel(place.month))
                if let range = placeRangeLabel(first: place.firstCaptured, last: place.lastCaptured) {
                    Text("·")
                    Text(range)
                }
            }
            .font(.caption)
            .foregroundStyle(PostcardTheme.secondaryInk)

            // Journal Note with SpeechDictation microphone button (reusing AppCore NoteField)
            NoteField(
                text: ann?.note,
                placeholder: "Add a place note… (e.g. best dosa here)",
                hints: [place.name, place.country].compactMap { $0 }
            ) { note in
                model.setPlaceNote(place, note)
            }
            .id(place.id)

            if offlineCount > 0 {
                Label(
                    "\(offlineCount) item\(offlineCount == 1 ? "" : "s") on a drive that isn't connected",
                    systemImage: "externaldrive.badge.exclamationmark"
                )
                .font(.caption)
                .foregroundStyle(PostcardPalette.clay)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(PostcardPalette.sunsetOrange.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func placeTitleEditor(_ place: PlaceSummary) -> some View {
        if isEditingName {
            TextField("Place name", text: $nameDraft)
                .textFieldStyle(.roundedBorder)
                .font(.title3.weight(.semibold))
                .focused($nameFocused)
                .onSubmit { commitRename(place) }
                .onExitCommand { isEditingName = false }
        } else {
            let hasName = !(place.name ?? "").isEmpty
            HStack(spacing: 5) {
                Text(hasName ? place.name! : "Unnamed place")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(hasName ? PostcardTheme.primaryInk : PostcardTheme.secondaryInk)
                    .lineLimit(2)
                    .onTapGesture(count: 2) { beginRename(place) }
                Button { beginRename(place) } label: {
                    Image(systemName: "pencil")
                        .font(.caption)
                        .foregroundStyle(PostcardTheme.secondaryInk)
                }
                .buttonStyle(.plain)
                .help("Rename place")
            }
        }
    }

    private func coverPickerButton(_ place: PlaceSummary) -> some View {
        Button {
            showCoverPicker.toggle()
        } label: {
            Label(model.annotation(for: place.id)?.coverPath == nil ? "Cover" : "Change", systemImage: "photo.artframe")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Choose manual or auto cover photo")
        .popover(isPresented: $showCoverPicker, arrowEdge: .bottom) {
            coverPickerPopover(place)
        }
    }

    private func coverPickerPopover(_ place: PlaceSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Place Cover Photo")
                    .font(.headline)
                Spacer()
                if model.annotation(for: place.id)?.coverPath != nil {
                    Button("Remove") {
                        model.setPlaceCover(place, path: nil)
                        showCoverPicker = false
                    }
                    .controlSize(.small)
                }
                if model.settings.autoPlaceCovers {
                    Button("Auto Pick") {
                        model.refreshAutoPlaceCovers()
                        showCoverPicker = false
                    }
                    .controlSize(.small)
                    .disabled(model.isScanning || model.isPickingPlaceCovers)
                }
            }

            if let selectedID = selectedMediaID,
               let selectedRow = candidatePhotos.first(where: { $0.id == selectedID }) {
                Button {
                    model.setPlaceCover(place, path: selectedRow.path)
                    showCoverPicker = false
                } label: {
                    Label("Use Selected Photo as Cover", systemImage: "checkmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(PostcardTheme.routeAccent)
            }

            if candidatePhotos.isEmpty {
                Text("No online photos found in this place.")
                    .font(.caption)
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 6)], spacing: 6) {
                        ForEach(candidatePhotos.prefix(48), id: \.id) { photo in
                            let isCurrent = model.annotation(for: place.id)?.coverPath == photo.path
                            Button {
                                model.setPlaceCover(place, path: photo.path)
                                showCoverPicker = false
                            } label: {
                                CoverImage(path: photo.path, pixels: 192)
                                    .frame(width: 68, height: 68)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(
                                                isCurrent ? PostcardPalette.sunsetOrange : Color.clear,
                                                lineWidth: 2.5
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 220)
            }
        }
        .padding(14)
        .frame(width: 310)
        .task(id: place.id) {
            await loadCandidatePhotos(for: place.id)
        }
    }

    // MARK: - Controls & Grid

    private func drawerControlsBar(_ place: PlaceSummary) -> some View {
        HStack(spacing: 8) {
            Toggle(isOn: $groupByDay) {
                Label("Group by day", systemImage: "calendar.day.timeline.left")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Group items by capture day")

            Picker("Sort", selection: $sort) {
                Text("Newest").tag(MediaGridSort.newestFirst)
                Text("Oldest").tag(MediaGridSort.oldestFirst)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 88)

            Spacer(minLength: 0)

            Button {
                revealAllInFinder()
            } label: {
                Label("Reveal All in Finder", systemImage: "folder")
            }
            .controlSize(.small)
            .help("Reveal all available files in Finder")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(PostcardTheme.topBarBackground.opacity(0.6))
    }

    @ViewBuilder
    private func drawerGridBody(_ place: PlaceSummary) -> some View {
        if gridMetadata.totalCount == 0 {
            ContentUnavailableView(
                "No Matching Items",
                systemImage: "photo.on.rectangle",
                description: Text("Try toggling Include inferred or changing the media/date filter.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let filter = activePlaceFilter {
            PostcardCollectionView(
                model: model,
                filter: filter,
                sort: sort,
                groupByDay: groupByDay,
                thumbnailSide: 98,
                totalCount: gridMetadata.totalCount,
                yearOffsets: gridMetadata.yearOffsets,
                reloadToken: reloadToken,
                jumpRequest: nil,
                scrollToSelection: true,
                selectedMediaID: $selectedMediaID,
                activeYear: $activeYear,
                onOpenDetail: { mediaID, contextIDs in
                    let sourceTitle = (place.name?.isEmpty == false) ? place.name! : "Map"
                    onOpenDetail(mediaID, contextIDs, sourceTitle)
                },
                onSetCover: { row in
                    model.setPlaceCover(place, path: row.path)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Data & Helpers

    private func reloadDrawerData() async {
        let placeIDs = target.placeIDs
        let aggFilter = aggregateFilter
        async let statsTask = model.loadDrawerStats(placeIDs: placeIDs, filter: aggFilter)

        if let filter = activePlaceFilter {
            async let metaTask = model.loadGridMetadata(filter: filter, sort: sort)
            let (stats, meta) = await (statsTask, metaTask)
            guard !Task.isCancelled else { return }
            totalStats = stats
            gridMetadata = meta
            reloadToken &+= 1
            if let placeID = filter.placeID {
                await refreshOfflineCount(placeID: placeID, filter: filter)
            }
        } else {
            let stats = await statsTask
            guard !Task.isCancelled else { return }
            totalStats = stats
            gridMetadata = .empty
            offlineCount = 0
        }
    }

    private func refreshOfflineCount(placeID: Int64, filter: MediaGridFilter) async {
        let paths = await model.loadDrawerPaths(placeIDs: [placeID], filter: filter)
        let missing = await Task.detached(priority: .utility) {
            paths.filter { !FileManager.default.fileExists(atPath: $0) }.count
        }.value
        guard !Task.isCancelled else { return }
        offlineCount = missing
    }

    private func loadCandidatePhotos(for placeID: Int64) async {
        let filter = model.makeMediaGridFilter(
            kind: .photos,
            includeHidden: false,
            gpsFilter: .all,
            placeID: placeID,
            query: nil
        )
        let rows = await model.loadMediaPage(filter: filter, sort: .newestFirst, limit: 80, offset: 0)
        let online = await Task.detached(priority: .utility) {
            rows.filter { FileManager.default.fileExists(atPath: $0.path) }
        }.value
        guard !Task.isCancelled else { return }
        candidatePhotos = online
    }

    private func revealAllInFinder() {
        let ids = target.placeIDs
        let filter = aggregateFilter
        Task {
            let paths = await model.loadDrawerPaths(placeIDs: ids, filter: filter)
            model.revealInFinder(paths: paths)
        }
    }

    private func beginRename(_ place: PlaceSummary) {
        nameDraft = place.name ?? ""
        isEditingName = true
        nameFocused = true
    }

    private func commitRename(_ place: PlaceSummary) {
        isEditingName = false
        let trimmed = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != place.name {
            model.renamePlace(id: place.id, name: trimmed)
        }
    }

    private static let gmtCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .gmt
        return c
    }()

    private func placeMonthLabel(_ month: String) -> String {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2,
              let date = Self.gmtCalendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1)) else {
            return month
        }
        return date.formatted(Date.FormatStyle(timeZone: .gmt).month(.wide).year())
    }

    private func placeRangeLabel(first: String?, last: String?) -> String? {
        guard let first, first.count >= 10,
              let d1 = parseDay(String(first.prefix(10))) else { return nil }
        let fullStyle = Date.FormatStyle(timeZone: .gmt).month(.abbreviated).day().year()
        guard let last, last.count >= 10,
              let d2 = parseDay(String(last.prefix(10))), d2 != d1 else {
            return d1.formatted(fullStyle)
        }
        let sameYear = Self.gmtCalendar.component(.year, from: d1) == Self.gmtCalendar.component(.year, from: d2)
        let shortStyle = Date.FormatStyle(timeZone: .gmt).month(.abbreviated).day()
        return "\(d1.formatted(sameYear ? shortStyle : fullStyle)) – \(d2.formatted(fullStyle))"
    }

    private func parseDay(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Self.gmtCalendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
