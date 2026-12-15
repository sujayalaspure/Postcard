import AppCore
import AppKit
import QuickLook
import SwiftUI
import TLEModels

/// Inspector panel: place header plus a thumbnail gallery of its photos and videos.
///
/// Opening: both photos and videos use Quick Look (`.quickLookPreview`), so arrow keys step through
/// every available item of the place and videos play with the system player controls, with no
/// extra player code to maintain.
public struct PlaceDetailView: View {
    @Environment(AppModel.self) private var model
    let placeID: Int64

    public init(placeID: Int64) { self.placeID = placeID }

    private enum KindFilter: String, CaseIterable, Identifiable {
        case all = "All", photos = "Photos", videos = "Videos"
        var id: String { rawValue }
    }

    @State private var items: [GalleryItem] = []
    @State private var photoCount = 0
    @State private var videoCount = 0
    @State private var offline: Set<String> = []
    @State private var offlineTask: Task<Void, Never>?
    @State private var kindFilter: KindFilter = .all
    @State private var groupByDay = true
    @State private var sections: [DaySection] = []
    @State private var visible: [GalleryItem] = []
    @State private var quickLookURLs: [URL] = []
    @State private var placeTrips: [Trip] = []
    @State private var selection: String?
    @State private var previewURL: URL?
    @State private var width: CGFloat = 400
    /// Place whose media is in `items` (cleared items show at once when the place changes).
    @State private var loadedPlaceID: Int64?
    @FocusState private var gridFocused: Bool

    private let spacing: CGFloat = 4
    private let padding: CGFloat = 12
    private let minCell: CGFloat = 96

    private var place: PlaceSummary? { model.places.first { $0.id == placeID } }

    private struct LoadKey: Hashable { let placeID: Int64; let count: Int }

    private var columnCount: Int {
        max(2, Int(((width - 2 * padding) + spacing) / (minCell + spacing)))
    }
    private var cellSide: CGFloat {
        let n = CGFloat(columnCount)
        return floor((width - 2 * padding - (n - 1) * spacing) / n)
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let place {
                PlaceHeader(place: place, offlineCount: offline.count,
                            counts: loadedPlaceID == placeID ? (photoCount, videoCount) : nil) {
                    items.map(\.media.path)
                }
                Divider()
                controls
                Divider()
                gallery
            } else {
                ContentUnavailableView("Place not found", systemImage: "mappin.slash")
            }
        }
        .background(.regularMaterial)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .quickLookPreview($previewURL, in: quickLookURLs)
        .task(id: LoadKey(placeID: placeID, count: place?.mediaCount ?? 0)) { await load() }
        .onChange(of: kindFilter) { rebuild() }
        .onChange(of: groupByDay) { rebuild() }
        .onChange(of: model.trips) { _, _ in refreshPlaceTrips() }
        .onChange(of: previewURL) {
            if let url = previewURL { selection = url.path }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            scheduleRefreshOffline()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            scheduleRefreshOffline()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            scheduleRefreshOffline()
        }
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 10) {
            Picker("Show", selection: $kindFilter) {
                ForEach(KindFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 220)

            Spacer(minLength: 0)

            Toggle(isOn: $groupByDay) {
                Label("Group by day", systemImage: "calendar")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Group items by capture day")

            if model.isScanning {
                ProgressView().controlSize(.small).help("Scanning…")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: Gallery

    @ViewBuilder private var gallery: some View {
        if loadedPlaceID != placeID {
            Color.clear   // loading: brief, so no spinner
        } else if visible.isEmpty {
            ContentUnavailableView(items.isEmpty ? "No media" : "Nothing matches",
                                   systemImage: "photo.on.rectangle",
                                   description: Text(items.isEmpty ? "This place has no files yet." : "Try another filter."))
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    let columns = Array(repeating: GridItem(.fixed(cellSide), spacing: spacing), count: columnCount)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: spacing, pinnedViews: .sectionHeaders) {
                        ForEach(sections) { section in
                            Section {
                                ForEach(section.items) { item in cell(item, trips: placeTrips) }
                            } header: {
                                if groupByDay { sectionHeader(section) }
                            }
                        }
                    }
                    .padding(.horizontal, padding)
                    .padding(.bottom, padding)
                }
                .focusable()
                .focused($gridFocused)
                .focusEffectDisabled()
                .onKeyPress(phases: [.down, .repeat]) { handleKey($0, proxy: proxy) }
            }
        }
    }

    private func sectionHeader(_ section: DaySection) -> some View {
        HStack {
            Text(section.title).font(.subheadline.weight(.semibold))
            Text("\(section.items.count)").font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func cell(_ item: GalleryItem, trips: [Trip]) -> some View {
        let isOffline = offline.contains(item.id)
        return ThumbnailCell(item: item, side: cellSide, isSelected: selection == item.id, isOffline: isOffline)
            .id(item.id)
            .onTapGesture(count: 2) { open(item) }
            .onTapGesture { selection = item.id; gridFocused = true }
            .contextMenu {
                Button("Open", systemImage: "eye") { open(item) }.disabled(isOffline)
                Button("Reveal in Finder", systemImage: "folder") { model.revealInFinder(paths: [item.media.path]) }
                    .disabled(isOffline)
                Button("Copy Path", systemImage: "doc.on.doc") { copyPath(item) }
                Divider()
                if let place {
                    Button("Set as Place Cover", systemImage: "photo.artframe") {
                        model.setPlaceCover(place, path: item.media.path)
                    }
                    .disabled(isOffline)
                    ForEach(trips) { trip in
                        Button("Set as Cover of Trip “\(trip.displayTitle)”", systemImage: "suitcase.rolling") {
                            model.setTripCover(trip, path: item.media.path)
                        }
                        .disabled(isOffline)
                    }
                }
                Divider()
                if let t = item.captureText { Text("Captured \(t)") }
                if let g = item.gpsSourceText { Text("GPS: \(g)") }
            }
    }

    // MARK: Actions

    private func open(_ item: GalleryItem) {
        guard !offline.contains(item.id) else { return }
        selection = item.id
        previewURL = item.url
    }

    private func copyPath(_ item: GalleryItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.media.path, forType: .string)
    }

    private func handleKey(_ press: KeyPress, proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !visible.isEmpty else { return .ignored }
        let current = selection.flatMap { id in visible.firstIndex { $0.id == id } }
        switch press.key {
        case .space, .return:
            guard let current else { return .ignored }
            open(visible[current])
            return .handled
        case .leftArrow, .rightArrow, .upArrow, .downArrow:
            let delta = switch press.key {
            case .leftArrow: -1
            case .rightArrow: 1
            case .upArrow: -columnCount
            default: columnCount
            }
            let next = current.map { min(max($0 + delta, 0), visible.count - 1) } ?? 0
            selection = visible[next].id
            withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(visible[next].id) }
            return .handled
        default:
            return .ignored
        }
    }

    // MARK: Data

    private func load() async {
        let start = ContinuousClock.now
        if loadedPlaceID != placeID {
            // Another place: drop the old grid right away instead of showing it until the new
            // items arrive.
            items = []; photoCount = 0; videoCount = 0; visible = []; quickLookURLs = []; sections = []; offline = []
            selection = nil
        }
        let loaded = await model.loadMedia(inPlace: placeID)
            .map(GalleryItem.init(media:))
            .filter { !$0.isHiddenFormat }
        guard !Task.isCancelled else { return }
        items = loaded
        let videos = loaded.reduce(0) { $0 + ($1.isVideo ? 1 : 0) }
        videoCount = videos
        photoCount = loaded.count - videos
        loadedPlaceID = placeID
        refreshPlaceTrips()
        if let selection, !loaded.contains(where: { $0.id == selection }) { self.selection = nil }
        rebuild()
        await refreshOffline()
        PerfLog.recordIfSlow("PlaceDetailView.load", since: start, slowMs: 0,
                             detail: "place=\(placeID) items=\(loaded.count) offline=\(offline.count)")
    }

    private func refreshPlaceTrips() {
        placeTrips = Array(model.allTrips().filter { $0.placeIDs.contains(placeID) }.reversed())
    }

    private func scheduleRefreshOffline() {
        offlineTask?.cancel()
        offlineTask = Task { await refreshOffline() }
    }

    private func refreshOffline() async {
        let paths = items.map(\.media.path)
        let missing = await PerfLog.measureAsync("PlaceDetailView.refreshOffline", slowMs: 50, detail: "count=\(paths.count)") {
            await Task.detached(priority: .utility) {
                Set(paths.filter { !FileManager.default.fileExists(atPath: $0) })
            }.value
        }
        guard !Task.isCancelled else { return }
        if missing != offline {
            offline = missing
            updateQuickLookURLs()
        }
    }

    private func updateQuickLookURLs() {
        quickLookURLs = visible.compactMap { offline.contains($0.id) ? nil : $0.url }
    }

    private func rebuild() {
        let filtered = items.filter {
            switch kindFilter {
            case .all: true
            case .photos: !$0.isVideo
            case .videos: $0.isVideo
            }
        }
        visible = filtered
        updateQuickLookURLs()
        guard groupByDay else {
            sections = [DaySection(id: "all", title: "", items: filtered)]
            return
        }
        var result: [DaySection] = []
        var currentDay: String??
        var bucket: [GalleryItem] = []
        func flush() {
            guard let day = currentDay, !bucket.isEmpty else { return }
            result.append(DaySection(id: day ?? "unknown", title: day.map(GalleryDates.dayTitle) ?? "Unknown date", items: bucket))
            bucket = []
        }
        for item in filtered {
            if currentDay == nil || currentDay! != item.day { flush(); currentDay = .some(item.day) }
            bucket.append(item)
        }
        flush()
        sections = result
    }
}
