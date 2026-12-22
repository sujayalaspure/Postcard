import AppCore
import AppKit
import MapFeature
import QuickLook
import SwiftUI
import TLEModels

public enum PostcardMapScreenMode: String, CaseIterable, Identifiable, Sendable {
    case map
    case trips

    public var id: String { rawValue }
}

/// Full Map + Trips workspace for Postcard V2, combining:
/// - Top filter bar (`All / Photos / Videos`, Place search, `Dates` popover reusing `FiltersView`,
///   `Include inferred`, `Route`, `Select Zone`, `Import Route`, `Year Stats`, `Year Recap`)
/// - High-FPS AppKit `PostcardMKMapView` with clustering, zoom-tier markers, and day-colored routes
/// - Synced `MapDrawerView` with `PostcardCollectionView` and V1 `PlaceHeader` editing
/// - Trips sidebar (`TripsPanel` parity: rename, `NoteField` dictation, cover picker, `New Trip`,
///   `Delete Trip`, `PostcardTripPlayer` playback, and GPX/Google Timeline route management)
/// - Cross-year `PlacePageView` sheet
public struct PostcardTripsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let mode: PostcardMapScreenMode
    public let externalMediaKind: MediaKindFilter
    public let externalSearchQuery: String
    public let onOpenDetail: (_ mediaID: Int64, _ contextIDs: [Int64], _ sourceTitle: String) -> Void

    @State private var localMediaKind: MediaKindFilter
    @State private var placeSearch = ""
    @State private var showDatesPopover = false
    @State private var includeInferred = true
    @State private var isSelectingZone = false
    @State private var activeZone: MapZoneBounds?
    @State private var drawerTarget: MapDrawerTarget?
    @State private var selectedDrawerMediaID: Int64?
    @State private var showTripsSidebar: Bool
    @State private var showImportedRoutesSheet = false

    @State private var placeGPSMap: [Int64: PlaceGPSBreakdown] = [:]
    @State private var importedRoutes: [ImportedRoute] = []
    @State private var hiddenRouteIDs: Set<Int64> = []
    @State private var zoomRequest: PostcardMapZoomRequest?
    @State private var placePagePresentation: PlacePagePresentation?

    private struct PlacePagePresentation: Identifiable {
        let place: PlaceSummary
        var id: Int64 { place.id }
    }

    @State private var tripPlayer = PostcardTripPlayer()

    public init(
        mode: PostcardMapScreenMode = .map,
        mediaKind: MediaKindFilter = .all,
        externalSearchQuery: String = "",
        onOpenDetail: @escaping (_ mediaID: Int64, _ contextIDs: [Int64], _ sourceTitle: String) -> Void = { _, _, _ in }
    ) {
        self.mode = mode
        self.externalMediaKind = mediaKind
        self.externalSearchQuery = externalSearchQuery
        self.onOpenDetail = onOpenDetail
        self._localMediaKind = State(initialValue: mediaKind)
        self._showTripsSidebar = State(initialValue: mode == .trips)
    }

    private var effectiveQuery: String {
        let local = placeSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        return externalSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedPlaces: [PlaceSummary] {
        var list = model.filteredPlaces

        if !includeInferred {
            list = list.filter { place in
                if let breakdown = placeGPSMap[place.id] {
                    return breakdown.exactCount > 0
                }
                return true
            }
        }

        if localMediaKind == .photos {
            list = list.filter { place in
                if let breakdown = placeGPSMap[place.id] { return breakdown.photoCount > 0 }
                return place.photoCount > 0
            }
        } else if localMediaKind == .videos {
            list = list.filter { place in
                if let breakdown = placeGPSMap[place.id] { return breakdown.videoCount > 0 }
                return place.videoCount > 0
            }
        }

        let q = effectiveQuery.lowercased()
        if !q.isEmpty {
            list = list.filter { place in
                if place.name?.lowercased().contains(q) == true { return true }
                if place.country?.lowercased().contains(q) == true { return true }
                if model.placeNotesByID[place.id]?.lowercased().contains(q) == true { return true }
                return false
            }
        }

        return list
    }

    private var visibleImportedRoutes: [ImportedRoute] {
        importedRoutes.filter { !hiddenRouteIDs.contains($0.id) }
    }

    /// Stop last reached with the trip card arrows; a place can be visited more than once per trip.
    @State private var tripStopIndex: Int?

    private func currentStopIndex(in trip: Trip) -> Int? {
        guard let placeID = model.selectedPlaceID else { return nil }
        if let i = tripStopIndex, trip.stops.indices.contains(i), trip.stops[i].placeID == placeID { return i }
        return trip.stops.firstIndex { $0.placeID == placeID }
    }

    private var focusedTrip: Trip? {
        // Only an explicitly chosen trip focuses the map; selecting a place keeps all places visible.
        guard model.settings.showRoute, let id = model.selectedTripID else { return nil }
        return model.trips.first { $0.id == id }
    }

    private struct MapDataKey: Equatable {
        let years: Set<Int>
        let months: Set<Int>
        let mediaKind: MediaKindFilter
        let placeCount: Int
        let totalMedia: Int
    }

    private var mapDataKey: MapDataKey {
        MapDataKey(
            years: model.filter.years,
            months: model.filter.months,
            mediaKind: localMediaKind,
            placeCount: model.filteredPlaces.count,
            totalMedia: model.libraryStatus?.totalMedia ?? 0
        )
    }

    public var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            topFilterBar
            Divider().overlay(PostcardTheme.hairlineBorder)

            HStack(spacing: 0) {
                mapStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let target = drawerTarget {
                    Divider().overlay(PostcardTheme.hairlineBorder)
                    MapDrawerView(
                        target: target,
                        mediaKind: localMediaKind,
                        includeInferred: includeInferred,
                        selectedMediaID: $selectedDrawerMediaID,
                        onClose: {
                            withAnimation(PostcardMotion.panel(reduceMotion)) {
                                drawerTarget = nil
                                model.selectedPlaceID = nil
                            }
                        },
                        onClearZone: target.isZone ? { clearZone() } : nil,
                        onOpenPlacePage: { place in
                            placePagePresentation = PlacePagePresentation(place: place)
                        },
                        onOpenDetail: onOpenDetail
                    )
                    .frame(width: 380)
                    .transition(PostcardMotion.trailingPanelTransition(reduceMotion))
                } else if showTripsSidebar {
                    Divider().overlay(PostcardTheme.hairlineBorder)
                    PostcardTripsSidebar(
                        importedRoutes: importedRoutes,
                        hiddenRouteIDs: $hiddenRouteIDs,
                        onPlayTrip: { trip in play(trip) },
                        onFocusTrip: { trip in focusTrip(trip) },
                        onImportRoute: { importRoute() },
                        onDeleteRoute: { route in deleteRoute(route) },
                        onZoomToRoute: { route in zoomToRoute(route) },
                        onAssignRouteToTrip: { route, tripID in assignRoute(route, toTripID: tripID) },
                        onClose: {
                            withAnimation(PostcardMotion.panel(reduceMotion)) { showTripsSidebar = false }
                        }
                    )
                    .frame(width: 340)
                    .transition(PostcardMotion.trailingPanelTransition(reduceMotion))
                }
            }
        }
        .background(PostcardTheme.canvasBackground)
        .onAppear {
            if mode == .trips {
                showTripsSidebar = true
                if !model.settings.showRoute {
                    model.settings.showRoute = true
                }
            }
        }
        .onChange(of: mode) { _, newMode in
            if newMode == .trips {
                showTripsSidebar = true
                drawerTarget = nil
                model.settings.showRoute = true
            }
        }
        .onChange(of: externalMediaKind) { _, next in
            localMediaKind = next
        }
        .onChange(of: model.selectedPlaceID) { _, newID in
            guard let newID else { return }
            if let place = model.places.first(where: { $0.id == newID }) {
                if drawerTarget == nil || !drawerTarget!.placeIDs.contains(newID) {
                    drawerTarget = .place(place)
                }
            }
        }
        .onChange(of: model.tripZoomRequest) { _, tripID in
            guard let tripID else { return }
            model.tripZoomRequest = nil
            guard let trip = model.trips.first(where: { $0.id == tripID }) else { return }
            if !trip.coordinates.isEmpty {
                zoomRequest = .fitCoordinates(trip.coordinates)
            }
        }
        // initial: "Show on Map" from the Library sets the request before this view exists.
        .onChange(of: model.mapZoomRequest, initial: true) { _, coords in
            guard let coords, !coords.isEmpty else { return }
            model.mapZoomRequest = nil
            if let mediaID = model.mapFocusMediaID {
                model.mapFocusMediaID = nil
                selectedDrawerMediaID = mediaID
                drawerTarget = model.places.first { $0.id == model.selectedPlaceID }.map { .place($0) }
            }
            zoomRequest = .fitCoordinates(coords)
        }
        .onChange(of: focusedTrip?.id) { _, id in
            if tripPlayer.isActive && id != tripPlayer.trip?.id {
                tripPlayer.stop(restoreCamera: false)
            }
        }
        .onDisappear {
            tripPlayer.stop(restoreCamera: false)
        }
        .task(id: mapDataKey) {
            await refreshMapData()
        }
        .task {
            importedRoutes = await model.loadImportedRoutes()
        }
        .sheet(item: $placePagePresentation) { presentation in
            PlacePageView(
                seedPlace: presentation.place,
                initialMediaKind: localMediaKind,
                initialIncludeInferred: includeInferred,
                onShowOnMap: { place in
                    model.selectedPlaceID = place.id
                    drawerTarget = .place(place)
                    zoomRequest = .focusPlace(place)
                },
                onClose: { placePagePresentation = nil },
                onOpenDetail: { mediaID, contextIDs, title in
                    placePagePresentation = nil
                    onOpenDetail(mediaID, contextIDs, title)
                }
            )
            .environment(model)
        }
    }

    // MARK: - Top Filter Bar

    private var topFilterBar: some View {
        @Bindable var model = model

        return HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                PostcardGlassGroup(spacing: 10) {
                    HStack(spacing: 8) {
                        // All / Photos / Videos
                        HStack(spacing: 2) {
                            ForEach([MediaKindFilter.all, .photos, .videos], id: \.self) { kind in
                                let selected = localMediaKind == kind
                                Button { localMediaKind = kind } label: {
                                    Text(kind == .all ? "All" : kind == .photos ? "Photos" : "Videos")
                                        .font(.callout.weight(selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? PostcardTheme.activePillInk : PostcardTheme.primaryInk)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(selected ? PostcardTheme.activePillFill : Color.clear, in: Capsule())
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(3)
                        .postcardGlass()

                        // Place search
                        HStack(spacing: 6) {
                            Image(systemName: "mappin.and.ellipse")
                                .font(.callout)
                                .foregroundStyle(PostcardTheme.secondaryInk)
                            TextField("Filter places…", text: $placeSearch)
                                .textFieldStyle(.plain)
                                .frame(width: 150)
                            if !placeSearch.isEmpty {
                                Button {
                                    placeSearch = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(PostcardTheme.secondaryInk)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .postcardGlass()

                        // Dates popover reusing V1 FiltersView
                        datesPopoverButton

                        glassToggle("Include inferred", systemImage: "questionmark.circle", isOn: $includeInferred,
                                    help: "Show or hide inferred GPS locations")

                        glassToggle("Route", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                                    isOn: $model.settings.showRoute, help: "Show day-colored trip routes")

                        glassToggle("Dots", systemImage: "circle.grid.3x3", isOn: Binding(
                            get: { model.settings.markerStyle == .dots },
                            set: { model.settings.markerStyle = $0 ? .dots : .pins }
                        ), help: "Switch between the default map and the dots view")

                        // Trips drawer toggle
                        glassToggle("Trips", systemImage: "suitcase.rolling", isOn: Binding(
                            get: { showTripsSidebar && drawerTarget == nil },
                            set: { open in
                                withAnimation(.ui(reduceMotion, 0.16)) {
                                    if open {
                                        drawerTarget = nil
                                        showTripsSidebar = true
                                        model.settings.showRoute = true
                                    } else {
                                        showTripsSidebar = false
                                    }
                                }
                            }
                        ), help: "Open Trips panel")

                        // GPX / Timeline Import
                        Button { importRoute() } label: {
                            PostcardGlassLabel(title: "Import Route", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.plain)
                        .help("Import a .gpx track or Google Timeline .json file")
                    }
                    .padding(.vertical, 1)
                }
            }

            PostcardGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Button { zoomRequest = .fitPlaces(displayedPlaces) } label: {
                        PostcardGlassLabel(title: "Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
                    }
                    .buttonStyle(.plain)
                    .disabled(displayedPlaces.isEmpty)
                    .help("Fit all filtered places")

                    Button { model.showRecapPoster = true } label: {
                        PostcardGlassLabel(title: "Year Recap", systemImage: "photo.stack")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(PostcardTheme.topBarBackground.opacity(0.8))
    }

    private func glassToggle(_ title: String, systemImage: String, isOn: Binding<Bool>, help: String) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            PostcardGlassLabel(title: title, systemImage: systemImage, active: isOn.wrappedValue)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var datesPopoverButton: some View {
        Button {
            showDatesPopover.toggle()
        } label: {
            PostcardGlassLabel(title: dateFilterTitle, systemImage: "calendar", active: model.filter.isActive)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showDatesPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                FiltersView()
                    .environment(model)
            }
            .padding(14)
            .frame(width: 288)
        }
        .help("Filter by Year and Month")
    }

    private var dateFilterTitle: String {
        guard model.filter.isActive else { return "Dates" }
        var parts: [String] = []
        if !model.filter.years.isEmpty {
            let ys = model.filter.years.sorted()
            parts.append(ys.count <= 2 ? ys.map(String.init).joined(separator: ", ") : "\(ys.count) yrs")
        }
        if !model.filter.months.isEmpty {
            parts.append("\(model.filter.months.count) mo")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Map Stage & Overlays

    private var mapStage: some View {
        ZStack {
            PostcardMKMapView(
                places: displayedPlaces,
                placeGPSMap: placeGPSMap,
                placeCoverPaths: model.placeCoverPaths,
                markerStyle: model.settings.markerStyle,
                trips: model.trips,
                focusedTrip: focusedTrip,
                showRoute: model.settings.showRoute,
                importedRoutes: visibleImportedRoutes,
                selectedPlaceID: model.selectedPlaceID,
                activeZone: activeZone,
                isSelectingZone: isSelectingZone,
                mediaKind: localMediaKind,
                includeInferred: includeInferred,
                yearMonthFilter: model.filter,
                storeURL: model.store?.url,
                sharedStore: model.store,
                tripPlayer: tripPlayer,
                zoomRequest: zoomRequest,
                onConsumeZoomRequest: { zoomRequest = nil },
                onSelectPlace: { place in
                    withAnimation(PostcardMotion.panel(reduceMotion)) {
                        model.selectedPlaceID = place.id
                        drawerTarget = .place(place)
                    }
                },
                onSelectCluster: { clusterPlaces in
                    withAnimation(PostcardMotion.panel(reduceMotion)) {
                        drawerTarget = .cluster(places: clusterPlaces, label: nil)
                    }
                },
                onSelectMediaMarker: { point in
                    selectedDrawerMediaID = point.id
                    if let placeID = point.placeID,
                       let place = model.places.first(where: { $0.id == placeID }) {
                        withAnimation(.ui(reduceMotion, 0.16)) {
                            model.selectedPlaceID = place.id
                            drawerTarget = .place(place)
                        }
                    } else {
                        onOpenDetail(point.id, [point.id], point.placeName ?? "Map")
                    }
                },
                onSelectMediaCluster: { mediaPoints in
                    let placeIDs = Set(mediaPoints.compactMap(\.placeID))
                    let matchedPlaces = displayedPlaces.filter { placeIDs.contains($0.id) }
                    if !matchedPlaces.isEmpty {
                        selectedDrawerMediaID = mediaPoints.first?.id
                        withAnimation(.ui(reduceMotion, 0.16)) {
                            drawerTarget = .cluster(places: matchedPlaces, label: nil)
                        }
                    } else if let first = mediaPoints.first {
                        onOpenDetail(first.id, mediaPoints.map(\.id), "Map Cluster")
                    }
                },
                onClearSelection: {
                    if activeZone == nil {
                        model.selectedPlaceID = nil
                    }
                },
                onZoneSelected: { bounds in
                    isSelectingZone = false
                    applyZoneSelection(bounds)
                },
                onCancelZoneSelection: {
                    isSelectingZone = false
                }
            )
            .background {
                PostcardPlaybackKeyMonitor(isEnabled: tripPlayer.isActive) { keyCode in
                    tripPlayer.handleKey(keyCode)
                }
            }

            if displayedPlaces.isEmpty && importedRoutes.isEmpty {
                emptyMapOverlay
            }
        }
        .overlay(alignment: .topLeading) {
            statusPill
                .padding(12)
        }
        .overlay(alignment: .bottomLeading) {
            if let trip = focusedTrip, !tripPlayer.isActive {
                PostcardTripCard(
                    trip: trip,
                    onClose: {
                        model.focusTrip(nil)
                        model.selectedPlaceID = nil
                    },
                    onFit: {
                        if !trip.coordinates.isEmpty {
                            zoomRequest = .fitCoordinates(trip.coordinates)
                        }
                    },
                    onPlay: { play(trip) },
                    stopIndex: currentStopIndex(in: trip),
                    onStep: { delta in
                        // No stop selected yet: › starts at the first stop.
                        let next = currentStopIndex(in: trip).map { $0 + delta } ?? 0
                        guard trip.stops.indices.contains(next),
                              let place = model.places.first(where: { $0.id == trip.stops[next].placeID }) else { return }
                        tripStopIndex = next
                        withAnimation(.ui(reduceMotion, 0.16)) {
                            model.selectedPlaceID = place.id
                            drawerTarget = .place(place)
                        }
                        zoomRequest = .focusPlace(place)
                    }
                )
                .padding(12)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) {
            if tripPlayer.isActive, let trip = tripPlayer.trip {
                PostcardPlaybackOverlay(player: tripPlayer, trip: trip)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private var statusPill: some View {
        let totalItems = displayedPlaces.reduce(0) { acc, p in
            acc + (placeGPSMap[p.id]?.totalCount ?? p.mediaCount)
        }
        return HStack(spacing: 8) {
            Label(
                "\(displayedPlaces.count.formatted()) places · \(totalItems.formatted()) items",
                systemImage: "mappin.and.ellipse"
            )
            .font(.caption.weight(.medium))
            .monospacedDigit()

            if !importedRoutes.isEmpty {
                Divider().frame(height: 12)
                Button {
                    showImportedRoutesSheet.toggle()
                } label: {
                    Label("\(importedRoutes.count) route\(importedRoutes.count == 1 ? "" : "s")", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showImportedRoutesSheet, arrowEdge: .bottom) {
                    importedRoutesPopover
                }
            }

            if isSelectingZone {
                Divider().frame(height: 12)
                Text("Drag a box on the map (Esc to cancel)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PostcardPalette.sunsetOrange)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .foregroundStyle(PostcardTheme.primaryInk)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
    }

    private var importedRoutesPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Imported GPX & Timeline Routes")
                    .font(.headline)
                Spacer()
                Button("Import…") {
                    showImportedRoutesSheet = false
                    importRoute()
                }
                .controlSize(.small)
            }
            Divider()
            ForEach(importedRoutes) { route in
                let isVisible = !hiddenRouteIDs.contains(route.id)
                HStack(spacing: 8) {
                    Toggle("", isOn: Binding(
                        get: { isVisible },
                        set: { show in
                            if show { hiddenRouteIDs.remove(route.id) } else { hiddenRouteIDs.insert(route.id) }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.checkbox)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(route.name)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        Text("\(route.sourceFormat.displayName) · \(route.points.count) pts · \(Int(route.distanceKm)) km")
                            .font(.caption2)
                            .foregroundStyle(PostcardTheme.secondaryInk)
                    }
                    Spacer()
                    Button("Zoom") {
                        showImportedRoutesSheet = false
                        zoomToRoute(route)
                    }
                    .controlSize(.small)
                    Button(role: .destructive) {
                        deleteRoute(route)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private var emptyMapOverlay: some View {
        VStack(spacing: 10) {
            Image(systemName: model.places.isEmpty ? "map" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(PostcardTheme.routeAccent)
            Text(model.places.isEmpty ? "No places yet" : "No places match these filters")
                .font(.title3.weight(.semibold))
                .foregroundStyle(PostcardTheme.primaryInk)
            Text(model.places.isEmpty
                 ? "Add a folder of photos and videos to see your places and routes."
                 : "Try clearing Year / Month, enabling Include inferred, or clearing the search filter.")
                .font(.callout)
                .foregroundStyle(PostcardTheme.secondaryInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1))
    }

    // MARK: - Actions

    private func refreshMapData() async {
        let map = await model.loadPlaceGPSMap(filter: model.filter, kind: localMediaKind)
        guard !Task.isCancelled else { return }
        placeGPSMap = map
    }

    private func applyZoneSelection(_ bounds: MapZoneBounds) {
        activeZone = bounds
        let gridFilter = model.makeMediaGridFilter(
            kind: localMediaKind,
            includeHidden: false,
            gpsFilter: includeInferred ? .all : .realOnly
        )
        Task {
            let dbPlaceIDs = Set(await model.loadPlaceIDsInZone(bounds, filter: gridFilter))
            let matched = displayedPlaces.filter {
                dbPlaceIDs.contains($0.id) || bounds.contains(latitude: $0.latitude, longitude: $0.longitude)
            }
            .sorted { $0.mediaCount > $1.mediaCount }

            await MainActor.run {
                withAnimation(.ui(reduceMotion, 0.18)) {
                    drawerTarget = .zone(bounds, places: matched)
                    if let first = matched.first {
                        model.selectedPlaceID = first.id
                    }
                }
            }
        }
    }

    private func clearZone() {
        activeZone = nil
        if drawerTarget?.isZone == true {
            drawerTarget = nil
        }
    }

    private func play(_ trip: Trip) {
        model.settings.showRoute = true
        tripPlayer.start(trip, model: model)
        model.focusTrip(trip)
    }

    private func focusTrip(_ trip: Trip?) {
        model.focusTrip(trip)
        if let trip, !trip.coordinates.isEmpty {
            zoomRequest = .fitCoordinates(trip.coordinates)
        }
    }

    private func importRoute() {
        Task {
            if let route = await model.presentImportRoutePanel(tripID: model.selectedTripID) {
                importedRoutes = await model.loadImportedRoutes()
                zoomToRoute(route)
            }
        }
    }

    private func deleteRoute(_ route: ImportedRoute) {
        Task {
            if await model.deleteImportedRoute(id: route.id) {
                importedRoutes = await model.loadImportedRoutes()
            }
        }
    }

    private func assignRoute(_ route: ImportedRoute, toTripID tripID: String?) {
        Task {
            if await model.assignImportedRoute(id: route.id, toTripID: tripID) {
                importedRoutes = await model.loadImportedRoutes()
            }
        }
    }

    private func zoomToRoute(_ route: ImportedRoute) {
        let coords = route.coordinates
        guard !coords.isEmpty else { return }
        zoomRequest = .fitCoordinates(coords)
    }
}

public typealias PostcardMapView = PostcardTripsView

// MARK: - Trips Sidebar (TripsPanel Parity)

private struct PostcardTripsSidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let importedRoutes: [ImportedRoute]
    @Binding var hiddenRouteIDs: Set<Int64>
    let onPlayTrip: (Trip) -> Void
    let onFocusTrip: (Trip?) -> Void
    let onImportRoute: () -> Void
    let onDeleteRoute: (ImportedRoute) -> Void
    let onZoomToRoute: (ImportedRoute) -> Void
    let onAssignRouteToTrip: (ImportedRoute, String?) -> Void
    let onClose: () -> Void

    @State private var search = ""
    @State private var editingTripID: String?
    @State private var draftName = ""
    @FocusState private var nameFieldFocused: Bool
    @State private var showNewTrip = false
    @State private var pendingDeletion: Trip?
    @State private var coverPickerTrip: Trip?

    var body: some View {
        let names = model.places.reduce(into: [Int64: String]()) { $0[$1.id] = $1.name }
        let entries = visibleTrips(names: names)

        VStack(spacing: 0) {
            header
            Divider().overlay(PostcardTheme.hairlineBorder)

            if model.trips.isEmpty && importedRoutes.isEmpty {
                ContentUnavailableView(
                    "No Trips",
                    systemImage: "suitcase.rolling",
                    description: Text(model.filter.isActive
                        ? "No trips in the current Year / Month filter."
                        : "Trips appear when photos at two or more places are taken within 36 hours of each other.")
                )
                .frame(maxHeight: .infinity)
            } else {
                List(selection: Binding(
                    get: { model.selectedTripID },
                    set: { id in onFocusTrip(model.trips.first { $0.id == id }) }
                )) {
                    if !entries.isEmpty {
                        Section("Trips (\(entries.count))") {
                            ForEach(entries, id: \.trip.id) { entry in
                                tripRow(entry.trip, route: entry.route)
                                    .tag(entry.trip.id)
                            }
                        }
                    }

                    if !importedRoutes.isEmpty {
                        Section("Imported Routes (\(importedRoutes.count))") {
                            ForEach(importedRoutes) { route in
                                importedRouteRow(route)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .background(PostcardTheme.canvasBackground)
        .sheet(isPresented: $showNewTrip) {
            PostcardNewTripSheet()
                .environment(model)
        }
        .sheet(item: $coverPickerTrip) { trip in
            TripCoverPickerSheet(trip: trip)
                .environment(model)
        }
        .confirmationDialog(
            "Delete \u{201C}\(pendingDeletion?.displayTitle ?? "")\u{201D}?",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            presenting: pendingDeletion
        ) { trip in
            Button("Delete Trip", role: .destructive) {
                model.deleteTrip(trip)
            }
        } message: { _ in
            Text("The trip, its note and cover are removed. Your photos are not touched.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Trips", systemImage: "suitcase.rolling")
                    .font(.headline)
                    .foregroundStyle(PostcardTheme.primaryInk)
                Text("\(model.trips.count)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(PostcardTheme.mutedPillFill, in: Capsule())

                Spacer()

                Button {
                    onImportRoute()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .controlSize(.small)
                .help("Import GPX or Google Timeline JSON route")

                Button {
                    showNewTrip = true
                } label: {
                    Image(systemName: "plus")
                }
                .controlSize(.small)
                .help("New trip from a folder of photos")
                .disabled(model.isScanning)

                if model.selectedTripID != nil {
                    Button("Show All") { onFocusTrip(nil) }
                        .controlSize(.small)
                }

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(PostcardTheme.secondaryInk)
                }
                .buttonStyle(.borderless)
                .help("Close Trips panel")
            }

            TextField("Search trips", text: $search, prompt: Text("Search by name, place, or month"))
                .textFieldStyle(.roundedBorder)
        }
        .padding(12)
        .background(PostcardTheme.topBarBackground)
    }

    @ViewBuilder
    private func tripRow(_ trip: Trip, route: String) -> some View {
        let isFocused = model.selectedTripID == trip.id
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(PostcardTripStyle.color(trip))
                    .frame(width: 4)
                    .frame(maxHeight: .infinity)

                if let cover = trip.coverPath {
                    CoverImage(path: cover, pixels: 192)
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 3) {
                    if editingTripID == trip.id {
                        TextField("Trip name", text: $draftName, prompt: Text("Name this trip"))
                            .textFieldStyle(.roundedBorder)
                            .focused($nameFieldFocused)
                            .onSubmit { commitRename(trip) }
                            .onExitCommand { editingTripID = nil }
                    } else {
                        HStack(spacing: 4) {
                            Text(trip.name ?? "Untitled trip")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(trip.name == nil ? PostcardTheme.secondaryInk : PostcardTheme.primaryInk)
                                .lineLimit(1)
                                .onTapGesture(count: 2) { startEditing(trip) }
                            Button {
                                startEditing(trip)
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.caption2)
                                    .foregroundStyle(PostcardTheme.secondaryInk)
                            }
                            .buttonStyle(.plain)
                            .help("Rename trip")
                        }
                    }

                    Text(trip.dateRangeTitle)
                        .font(.callout)
                        .foregroundStyle(PostcardTheme.primaryInk)

                    if trip.folder != nil && trip.stops.isEmpty {
                        Text("No located photos in this folder for these dates")
                            .font(.caption)
                            .foregroundStyle(PostcardTheme.secondaryInk)
                    } else {
                        Text("\(trip.placeIDs.count) places · \(Int(trip.distanceKm).formatted()) km · \(trip.mediaCount.formatted()) items")
                            .font(.caption)
                            .foregroundStyle(PostcardTheme.secondaryInk)
                            .monospacedDigit()
                            .lineLimit(1)
                    }

                    if let folder = trip.folder {
                        Label((folder as NSString).lastPathComponent, systemImage: "folder")
                            .font(.caption2)
                            .foregroundStyle(PostcardTheme.secondaryInk)
                            .lineLimit(1)
                    }

                    if !route.isEmpty {
                        Text(route)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 0)

                if !trip.stops.isEmpty {
                    Button {
                        onPlayTrip(trip)
                    } label: {
                        Image(systemName: "play.circle.fill")
                            .font(.title3)
                            .foregroundStyle(PostcardTripStyle.color(trip))
                    }
                    .buttonStyle(.plain)
                    .help("Play trip")
                }
            }

            if isFocused {
                NoteField(
                    text: trip.note,
                    placeholder: "Trip journal: add a note…",
                    hints: model.places.filter { trip.placeIDs.contains($0.id) }.flatMap { [$0.name, $0.country].compactMap { $0 } }
                ) { note in
                    model.setTripNote(trip, note)
                }
                .id(trip.id)
                .font(.caption)

                HStack(spacing: 8) {
                    Button("Cover…") {
                        coverPickerTrip = trip
                    }
                    .controlSize(.mini)

                    if trip.coverPath != nil {
                        Button("Remove Cover") {
                            model.setTripCover(trip, path: nil)
                        }
                        .controlSize(.mini)
                    }

                    Spacer()

                    if trip.folder != nil {
                        Button("Delete…", role: .destructive) {
                            pendingDeletion = trip
                        }
                        .controlSize(.mini)
                    }
                }
            } else if let note = trip.note {
                Label(note, systemImage: "text.quote")
                    .font(.caption)
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Rename…") { startEditing(trip) }
            if trip.name != nil {
                Button("Remove Name") { model.renameTrip(trip, to: "") }
            }
            Button("Choose Cover Photo…") { coverPickerTrip = trip }
            if trip.coverPath != nil {
                Button("Remove Cover Photo") { model.setTripCover(trip, path: nil) }
            }
            Divider()
            Button("Show on Map") { onFocusTrip(trip) }
            if !trip.stops.isEmpty {
                Button("Play Trip", systemImage: "play.fill") { onPlayTrip(trip) }
            }
            if let folder = trip.folder {
                Button("Show Folder in Finder") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
                }
                Divider()
                Button("Delete Trip…", role: .destructive) { pendingDeletion = trip }
            }
        }
    }

    private func importedRouteRow(_ route: ImportedRoute) -> some View {
        let isVisible = !hiddenRouteIDs.contains(route.id)
        return HStack(spacing: 8) {
            Button {
                if isVisible { hiddenRouteIDs.insert(route.id) } else { hiddenRouteIDs.remove(route.id) }
            } label: {
                Image(systemName: isVisible ? "eye.fill" : "eye.slash")
                    .foregroundStyle(isVisible ? PostcardPalette.sunsetOrange : PostcardTheme.secondaryInk)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(route.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text("\(route.sourceFormat.displayName) · \(route.points.count) pts · \(Int(route.distanceKm)) km")
                    .font(.caption2)
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .monospacedDigit()
            }

            Spacer()

            Button("Zoom") { onZoomToRoute(route) }
                .controlSize(.mini)
        }
        .contextMenu {
            Button("Zoom to Route") { onZoomToRoute(route) }
            Menu("Link to Trip") {
                Button("None") { onAssignRouteToTrip(route, nil) }
                ForEach(model.trips) { trip in
                    Button(trip.displayTitle) { onAssignRouteToTrip(route, trip.id) }
                }
            }
            Divider()
            Button("Delete Route", role: .destructive) { onDeleteRoute(route) }
        }
    }

    private func visibleTrips(names: [Int64: String]) -> [(trip: Trip, route: String)] {
        let all = model.trips.reversed()
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else {
            return all.map { ($0, routeSummary($0, names: names)) }
        }
        return all.compactMap { trip in
            let route = routeSummary(trip, names: names)
            if trip.name?.lowercased().contains(query) == true
                || trip.dateRangeTitle.lowercased().contains(query)
                || trip.note?.lowercased().contains(query) == true
                || route.lowercased().contains(query) {
                return (trip, route)
            }
            return nil
        }
    }

    private func routeSummary(_ trip: Trip, names: [Int64: String]) -> String {
        var seen = Set<String>()
        let ordered = trip.stops.compactMap { names[$0.placeID] ?? nil }.filter { seen.insert($0).inserted }
        guard let first = ordered.first else { return "" }
        if ordered.count <= 4 { return ordered.joined(separator: " → ") }
        return "\(first) → \(ordered[1]) → … → \(ordered.last!)"
    }

    private func startEditing(_ trip: Trip) {
        draftName = trip.name ?? ""
        editingTripID = trip.id
        DispatchQueue.main.async { nameFieldFocused = true }
    }

    private func commitRename(_ trip: Trip) {
        model.renameTrip(trip, to: draftName)
        editingTripID = nil
    }
}

// MARK: - New Trip & Cover Picker Sheets

private struct PostcardNewTripSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var start = Date()
    @State private var end = Date()
    @State private var folder: URL?

    var body: some View {
        Form {
            TextField("Name", text: $name, prompt: Text("Goa with friends"))
            DatePicker("Start", selection: $start, displayedComponents: .date)
            DatePicker("End", selection: $end, in: start..., displayedComponents: .date)
            LabeledContent("Photos") {
                HStack {
                    Text(folder?.lastPathComponent ?? "No folder chosen")
                        .foregroundStyle(folder == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…", action: chooseFolder)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .navigationTitle("New Trip")
        .onChange(of: start) { _, new in if end < new { end = new } }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") {
                    if let folder {
                        model.createTrip(name: name, from: start, to: end, folder: folder)
                    }
                    dismiss()
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || folder == nil)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder with this trip's photos and videos"
        if panel.runModal() == .OK { folder = panel.url }
    }
}

private struct TripCoverPickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let trip: Trip
    @State private var candidates: [MediaSummary] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Choose Cover for \u{201C}\(trip.displayTitle)\u{201D}")
                    .font(.headline)
                Spacer()
                if trip.coverPath != nil {
                    Button("Remove Cover") {
                        model.setTripCover(trip, path: nil)
                        dismiss()
                    }
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if candidates.isEmpty {
                ContentUnavailableView("No Online Photos", systemImage: "photo")
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                        ForEach(candidates, id: \.path) { item in
                            let isCurrent = trip.coverPath == item.path
                            Button {
                                model.setTripCover(trip, path: item.path)
                                dismiss()
                            } label: {
                                CoverImage(path: item.path, pixels: 192)
                                    .frame(width: 84, height: 84)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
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
                .frame(minHeight: 260)
            }
        }
        .padding(16)
        .frame(width: 480, height: 380)
        .task(id: trip.id) {
            var collected: [MediaSummary] = []
            for placeID in trip.placeIDs.prefix(12) {
                let rows = await model.loadMedia(inPlace: placeID)
                collected.append(contentsOf: rows.filter { $0.kind == .photo })
                if collected.count >= 60 { break }
            }
            let online = await Task.detached(priority: .utility) {
                collected.filter { FileManager.default.fileExists(atPath: $0.path) }
            }.value
            guard !Task.isCancelled else { return }
            candidates = Array(online.prefix(60))
        }
    }
}

// MARK: - Focused Trip Card & Playback Overlay

private struct PostcardTripCard: View {
    @Environment(AppModel.self) private var model
    let trip: Trip
    let onClose: () -> Void
    let onFit: () -> Void
    let onPlay: () -> Void
    /// Index of the selected stop in `trip.stops`, or nil when no stop is selected.
    let stopIndex: Int?
    let onStep: (Int) -> Void

    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(PostcardTripStyle.color(trip))
                .frame(width: 4)
                .frame(maxHeight: .infinity)

            if let cover = trip.coverPath {
                CoverImage(path: cover, pixels: 192)
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contextMenu { Button("Remove Cover Photo") { model.setTripCover(trip, path: nil) } }
            }

            VStack(alignment: .leading, spacing: 4) {
                if isEditing {
                    HStack(spacing: 6) {
                        TextField("Trip name", text: $draft, prompt: Text("Name this trip"))
                            .textFieldStyle(.roundedBorder)
                            .font(.callout.weight(.semibold))
                            .frame(minWidth: 180)
                            .focused($fieldFocused)
                            .onSubmit { commit() }
                            .onExitCommand { isEditing = false }
                        Button("Save", action: commit)
                            .controlSize(.small)
                    }
                } else {
                    HStack(spacing: 6) {
                        Text(trip.name ?? "Untitled trip")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(trip.name == nil ? PostcardTheme.secondaryInk : PostcardTheme.primaryInk)
                            .lineLimit(1)
                            .onTapGesture(count: 2) { startEditing() }
                        Button(action: startEditing) {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                    }
                }

                Text("\(trip.dateRangeTitle) · \(trip.placeIDs.count) places · \(Int(trip.distanceKm).formatted()) km · \(trip.mediaCount.formatted()) items")
                    .font(.caption)
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .monospacedDigit()
                    .lineLimit(1)

                NoteField(
                    text: trip.note,
                    placeholder: "Trip journal: add a note…",
                    hints: model.places.filter { trip.placeIDs.contains($0.id) }.flatMap { [$0.name, $0.country].compactMap { $0 } }
                ) { note in
                    model.setTripNote(trip, note)
                }
                .id(trip.id)
                .font(.callout)
            }

            if trip.stops.count > 1 {
                HStack(spacing: 2) {
                    Button { onStep(-1) } label: { Image(systemName: "chevron.left") }
                        .disabled((stopIndex ?? 0) <= 0)
                        .help("Previous stop")
                    Text(stopIndex.map { "\($0 + 1)/\(trip.stops.count)" } ?? "–/\(trip.stops.count)")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(PostcardTheme.secondaryInk)
                        .frame(minWidth: 36)
                    Button { onStep(1) } label: { Image(systemName: "chevron.right") }
                        .disabled((stopIndex ?? -1) >= trip.stops.count - 1)
                        .help("Next stop")
                }
                .buttonStyle(.borderless)
            }

            if !trip.stops.isEmpty {
                Button(action: onPlay) {
                    Image(systemName: "play.circle.fill")
                        .font(.title3)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(PostcardTripStyle.color(trip))
                .help("Play trip")
            }

            Button(action: onFit) {
                Image(systemName: "scope")
            }
            .buttonStyle(.borderless)
            .help("Zoom to this trip")

            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(PostcardTheme.secondaryInk)
            .help("Show all trips")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 480, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
        .onChange(of: trip.id) { _, _ in isEditing = false }
    }

    private func startEditing() {
        draft = trip.name ?? ""
        isEditing = true
        DispatchQueue.main.async { fieldFocused = true }
    }

    private func commit() {
        model.renameTrip(trip, to: draft)
        isEditing = false
    }
}

private struct PostcardPlaybackOverlay: View {
    @Environment(AppModel.self) private var model
    @Bindable var player: PostcardTripPlayer
    let trip: Trip

    private var color: Color { PostcardTripStyle.color(trip) }

    var body: some View {
        VStack(spacing: 10) {
            header
            if !player.thumbs.isEmpty {
                strip.transition(.opacity)
            }
            if player.phase == .finished {
                finishedBar
            } else {
                controls
            }
        }
        .padding(14)
        .frame(maxWidth: 560)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
        .quickLookPreview($player.previewURL, in: player.thumbs.map(\.url))
        .animation(.easeInOut(duration: 0.25), value: player.thumbs.isEmpty)
    }

    @ViewBuilder
    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            if let stop = player.currentStop {
                Text("\(player.index + 1) / \(player.stops.count)")
                    .font(.callout.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(color, in: Capsule())

                VStack(alignment: .leading, spacing: 1) {
                    Text(player.title(for: stop))
                        .font(.headline)
                        .lineLimit(1)
                    Text(player.arrivalText(stop))
                        .font(.caption)
                        .foregroundStyle(PostcardTheme.secondaryInk)
                        .monospacedDigit()
                    if let note = player.note(for: stop) {
                        Label(note, systemImage: "text.quote")
                            .font(.callout)
                            .italic()
                            .lineLimit(2)
                            .padding(.top, 2)
                    }
                }
                .id(stop.id)
                .transition(.opacity)
            } else if player.phase == .overview {
                Image(systemName: "map")
                    .foregroundStyle(color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(trip.displayTitle)
                        .font(.headline)
                        .lineLimit(1)
                    Text("\(player.stops.count) stops · \(Int(trip.distanceKm).formatted()) km")
                        .font(.caption)
                        .foregroundStyle(PostcardTheme.secondaryInk)
                }
            }
            Spacer(minLength: 0)
            if player.isPaused {
                Label("Paused", systemImage: "pause.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(PostcardTheme.secondaryInk)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: player.index)
    }

    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            LazyHStack(spacing: 8) {
                ForEach(player.thumbs) { thumb in
                    PostcardStopThumbCell(thumb: thumb, player: player)
                        .contextMenu {
                            Button("Open", systemImage: "eye") { player.preview(thumb) }
                            Button("Reveal in Finder", systemImage: "folder") {
                                player.pause()
                                model.revealInFinder(paths: [thumb.media.path])
                            }
                            Divider()
                            if let pid = thumb.media.placeID,
                               let place = model.places.first(where: { $0.id == pid }) {
                                Button("Set as Place Cover", systemImage: "photo.artframe") {
                                    model.setPlaceCover(place, path: thumb.media.path)
                                }
                            }
                            Button("Set as Trip Cover", systemImage: "suitcase.rolling") {
                                model.setTripCover(trip, path: thumb.media.path)
                            }
                        }
                }
            }
            .padding(.vertical, 1)
        }
        .id(player.currentStop?.id)
        .frame(height: 76)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button { player.previous() } label: { Image(systemName: "backward.fill") }
                .disabled(!player.canGoBack)
                .help("Previous stop (←)")
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPaused ? "play.fill" : "pause.fill")
                    .frame(width: 18, height: 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(color)
            .help(player.isPaused ? "Play (Space)" : "Pause (Space)")
            Button { player.next() } label: { Image(systemName: "forward.fill") }
                .disabled(!player.canGoForward)
                .help("Next stop (→)")

            ProgressView(value: player.overallProgress)
                .progressViewStyle(.linear)
                .tint(color)
                .animation(.linear(duration: 0.1), value: player.overallProgress)

            Menu {
                Picker("Speed", selection: $player.speed) {
                    ForEach([0.5, 1.0, 2.0], id: \.self) { s in
                        Text(s == 0.5 ? "0.5×" : "\(Int(s))×").tag(s)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(player.speed == 0.5 ? "0.5×" : "\(Int(player.speed))×")
                    .monospacedDigit()
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button { player.stop() } label: { Image(systemName: "stop.fill") }
                .help("Stop playback (Esc)")
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
    }

    private var finishedBar: some View {
        HStack(spacing: 10) {
            Label("Trip complete", systemImage: "flag.checkered")
                .font(.callout.weight(.medium))
            Spacer()
            Button { player.previous() } label: { Label("Last stop", systemImage: "backward.fill") }
            Button { player.replay() } label: { Label("Replay", systemImage: "arrow.counterclockwise") }
                .buttonStyle(.borderedProminent)
                .tint(color)
            Button("Done") { player.stop() }
        }
    }
}

private struct PostcardStopThumbCell: View {
    let thumb: PostcardStopThumb
    let player: PostcardTripPlayer
    @State private var image: NSImage?

    var body: some View {
        Button { player.preview(thumb) } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.quaternary)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .allowsHitTesting(false)
                        .frame(width: 96, height: 72)
                        .clipped()
                } else {
                    Image(systemName: thumb.isVideo ? "video" : "photo")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 96, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                if thumb.isVideo {
                    Image(systemName: "video.fill")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .padding(4)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.25)))
        }
        .buttonStyle(.plain)
        .task(id: thumb.id) {
            image = await player.thumbnail(for: thumb.media)
        }
    }
}

private struct PostcardPlaybackKeyMonitor: NSViewRepresentable {
    var isEnabled: Bool
    var onKey: (UInt16) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let v = MonitorView()
        v.isEnabled = isEnabled
        v.onKey = onKey
        return v
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.isEnabled = isEnabled
        view.onKey = onKey
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView {
        var isEnabled = false
        var onKey: ((UInt16) -> Bool)?
        private nonisolated(unsafe) var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self,
                      self.isEnabled,
                      let window = self.window,
                      event.window === window,
                      window.isKeyWindow,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                      !(window.firstResponder is NSText) else {
                    return event
                }
                if self.onKey?(event.keyCode) == true { return nil }
                return event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
