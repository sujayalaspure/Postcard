import AppCore
import MapKit
import SwiftUI
import TLEModels

/// Main map: one marker per filtered place, optional route, overlay controls.
public struct MapScreen: View {
    @Environment(AppModel.self) private var model
    @State private var position: MapCameraPosition = .automatic
    @State private var hadPlaces = false
    /// Latest camera reported by the map, used as the starting point for scroll-to-zoom.
    @State private var camera: MapCamera?
    /// Latest visible region, used to tell how far out the user is zoomed (in km).
    @State private var visibleRegion: MKCoordinateRegion?
    /// Trip playback (flies the map from stop to stop).
    @State private var player = TripPlayer()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let requests = PlaybackRequests.shared

    public init() {}

    public var body: some View {
        PerfLog.measure("MapScreen.body", slowMs: 16,
                        detail: "places=\(model.filteredPlaces.count) trips=\(model.trips.count) playing=\(player.isActive)") {
            mapBody
        }
    }

    @ViewBuilder
    private var mapBody: some View {
        let places = model.filteredPlaces
        let selection = Binding<Int64?>(
            get: { model.selectedPlaceID },
            set: { model.selectedPlaceID = $0 }
        )
        let maxCount = max(places.map(\.mediaCount).max() ?? 1, 1)
        let trips = model.settings.showRoute ? model.trips : []
        let focused = model.settings.showRoute ? model.focusedTrip(in: trips) : nil
        let focusedPlaces = focused?.placeIDs

        ZStack {
            MapReader { proxy in
            Map(position: $position, selection: selection) {
                // Trip routes: faded when another trip is focused, focused trip drawn last (on top).
                ForEach(trips.filter { $0.id != focused?.id }) { trip in
                    let path = RouteGeometry.path(for: trip)
                    let dim = focused != nil
                    MapPolyline(coordinates: path)
                        .stroke(.white.opacity(dim ? 0.25 : 0.85), style: StrokeStyle(lineWidth: dim ? 3.5 : 5.5, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: path)
                        .stroke(TripStyle.color(trip).opacity(dim ? 0.3 : 0.9), style: StrokeStyle(lineWidth: dim ? 1.5 : 3, lineCap: .round, lineJoin: .round))
                }
                if let trip = focused, player.isActive, player.trip?.id == trip.id {
                    // Playback: the remaining route is faint, the travelled part bright and thick.
                    let color = TripStyle.color(trip)
                    if player.remaining.count > 1 {
                        MapPolyline(coordinates: player.remaining)
                            .stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                        MapPolyline(coordinates: player.remaining)
                            .stroke(color.opacity(0.4), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    }
                    if player.travelled.count > 1 {
                        MapPolyline(coordinates: player.travelled)
                            .stroke(.white, style: StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .round))
                        MapPolyline(coordinates: player.travelled)
                            .stroke(color, style: StrokeStyle(lineWidth: 6.5, lineCap: .round, lineJoin: .round))
                    }
                } else if let trip = focused {
                    let path = RouteGeometry.path(for: trip)
                    MapPolyline(coordinates: path)
                        .stroke(.white, style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: path)
                        .stroke(TripStyle.color(trip), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
                    if trip.stops.count <= 80 {
                        ForEach(RouteGeometry.arrows(for: trip), id: \.id) { arrow in
                            Annotation("", coordinate: arrow.coordinate, anchor: .center) {
                                RouteArrow(angle: arrow.angle, color: TripStyle.color(trip))
                            }
                        }
                    }
                }
                PlaceMarkers(places: places, style: model.settings.markerStyle, maxCount: maxCount,
                             covers: model.placeAnnotations.compactMapValues(\.coverPath),
                             focusedPlaces: focusedPlaces, selectedID: model.selectedPlaceID)
                if let trip = focused {
                    ForEach(stopLabels(for: trip)) { label in
                        Annotation("", coordinate: label.coordinate, anchor: .center) {
                            StopBadge(text: label.text, isStart: label.isStart, color: TripStyle.color(trip))
                        }
                    }
                    if player.isActive, player.trip?.id == trip.id, let marker = player.marker {
                        Annotation("", coordinate: marker, anchor: .center) {
                            PlaybackMarker(color: TripStyle.color(trip))
                        }
                    }
                }
            }
            .mapControls {
                MapCompass()
                MapScaleView()
                MapZoomStepper()
            }
            .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
            .onMapCameraChange(frequency: .continuous) { context in
                camera = context.camera
                visibleRegion = context.region
            }
            .background {
                PlaybackInputCatcher(isEnabled: player.isActive,
                                     onInteract: { player.userInteracted() },
                                     onKey: { player.handleKey($0) })
            }
            .background {
                ScrollZoomCatcher(isEnabled: !model.showSearch) { point, factor in
                    guard let current = camera else { return }
                    player.userInteracted()
                    let anchor = proxy.convert(point, from: .local)
                    let next = ScrollZoomMath.zoom(current, by: factor, around: anchor)
                    camera = next
                    position = .camera(next)
                }
            }
            }

            if places.isEmpty {
                EmptyMapState(hasLibrary: !model.places.isEmpty, isScanning: model.isScanning)
            }
        }
        .overlay(alignment: .topTrailing) {
            controls(places: places)
                .padding(12)
        }
        .overlay(alignment: .bottomLeading) {
            Group {
                if let trip = focused, !player.isActive {
                    TripCard(trip: trip, placeCount: trip.placeIDs.count,
                             onClose: { model.focusTrip(nil); model.selectedPlaceID = nil },
                             onFit: { fit(coordinates: trip.coordinates, animated: true) },
                             onPlay: { play(trip) })
                        .padding(12)
                        .padding(.bottom, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.ui(reduceMotion), value: focused?.id)
            .animation(.ui(reduceMotion, 0.3), value: player.isActive)
        }
        .overlay(alignment: .bottom) {
            Group {
                if player.isActive, let trip = player.trip {
                    PlaybackOverlay(player: player, trip: trip)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 28)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.ui(reduceMotion, 0.3), value: player.isActive)
        }
        .onAppear {
            fit(places, animated: false); hadPlaces = !places.isEmpty
            player.camera = TripPlayer.CameraDriver(
                fit: { coordinates, duration in fit(coordinates: coordinates, animated: true, duration: duration) },
                fly: { cam, duration in
                    PerfLog.event("MAP", String(format: "fly duration=%.2fs dist=%.0fm", duration, cam.distance))
                    withAnimation(.easeInOut(duration: duration)) { position = .camera(cam) }
                })
            handlePlayRequest()
        }
        .onDisappear { player.stop(restoreCamera: false) }
        .onChange(of: requests.pending) { _, _ in handlePlayRequest() }
        .onChange(of: focused?.id) { _, id in
            PerfLog.event("MAP", "focusedTrip -> \(id ?? "nil") active=\(player.isActive) activeTrip=\(player.trip?.id ?? "nil")")
            // Another trip (or none) was picked: playback belongs to the old one.
            if player.isActive, id != player.trip?.id { player.stop(restoreCamera: false) }
        }
        .onChange(of: model.filter) { _, _ in fit(model.filteredPlaces, animated: true) }
        .onChange(of: places.count) { old, new in
            // Only auto-fit on reloads when the map was empty before (e.g. first scan results).
            if old == 0, new > 0 { fit(model.filteredPlaces, animated: true) }
            hadPlaces = new > 0
        }
        .onChange(of: model.mapZoomRequest) { _, coordinates in
            guard let coordinates, !coordinates.isEmpty else { return }
            model.mapZoomRequest = nil
            fit(coordinates: coordinates, animated: true)
        }
        .onChange(of: model.tripZoomRequest) { _, id in
            guard let id else { return }
            model.tripZoomRequest = nil
            if player.isActive, player.trip?.id == id { return }   // playback does its own camera work
            guard let trip = model.trips.first(where: { $0.id == id }) else { return }
            fit(coordinates: trip.coordinates, animated: true)
        }
        .onChange(of: model.selectedPlaceID) { _, id in
            PerfLog.event("MAP", "selectedPlaceID -> \(id.map(String.init) ?? "nil") active=\(player.isActive)")
            if let id {
                if player.isActive, let activeTrip = player.trip, !activeTrip.placeIDs.contains(id) {
                    player.stop(restoreCamera: false)
                } else {
                    player.pause()
                }
            }
            guard let id, let p = model.places.first(where: { $0.id == id }) else { return }
            // Pan to the place but keep the user's current zoom (and heading/pitch), so selecting
            // a marker never jumps in or out. The place panel opening narrows the map, so
            // centring keeps the selected place in view.
            let current = camera
            let center = CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude)
            if model.settings.zoomOnSelect {
                // Zoom in to about `selectionZoomKm` km around the place (Settings ▸ General), but
                // never zoom out: if the user is already closer than that, keep their zoom.
                let targetKm = min(max(model.settings.selectionZoomKm, AppSettings.selectionZoomRange.lowerBound),
                                   AppSettings.selectionZoomRange.upperBound)
                let metres = targetKm * 1000
                if let visibleKm = Self.visibleKm(visibleRegion), visibleKm <= targetKm * 1.05 {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) {
                        position = .camera(MapCamera(centerCoordinate: center,
                                                     distance: current?.distance ?? metres,
                                                     heading: current?.heading ?? 0,
                                                     pitch: current?.pitch ?? 0))
                    }
                    return
                }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) {
                    position = .region(MKCoordinateRegion(center: center, latitudinalMeters: metres, longitudinalMeters: metres))
                }
                return
            }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) {
                position = .camera(MapCamera(
                    centerCoordinate: CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude),
                    distance: current?.distance ?? 400_000,
                    heading: current?.heading ?? 0,
                    pitch: current?.pitch ?? 0))
            }
        }
        .navigationTitle("Map")
    }

    /// Shorter side of the visible map in km (a target "N km" region is fitted the same way).
    static func visibleKm(_ region: MKCoordinateRegion?) -> Double? {
        guard let r = region else { return nil }
        let kmPerDegree = 111.32
        let height = r.span.latitudeDelta * kmPerDegree
        let width = r.span.longitudeDelta * kmPerDegree * cos(r.center.latitude * .pi / 180)
        let km = min(height, width)
        return km.isFinite && km > 0 ? km : nil
    }

    // MARK: Controls

    @ViewBuilder
    private func controls(places: [PlaceSummary]) -> some View {
        @Bindable var model = model
        let media = places.reduce(0) { $0 + $1.mediaCount }
        VStack(alignment: .trailing, spacing: 8) {
            HStack(spacing: 10) {
                Toggle(isOn: $model.settings.showRoute) {
                    Label("Route", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                }
                .toggleStyle(.button)
                .help("Show trips as routes")

                Toggle(isOn: Binding(get: { model.showTripsPanel },
                                     set: { open in
                                         model.showTripsPanel = open
                                         if open { model.settings.showRoute = true; model.selectedPlaceID = nil }
                                     })) {
                    Label("Trips", systemImage: "suitcase.rolling")
                }
                .toggleStyle(.button)
                .help("Show the list of trips")

                Picker("Markers", selection: $model.settings.markerStyle) {
                    ForEach(MarkerStyle.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Marker style")

                Button {
                    fit(places, animated: true)
                } label: {
                    Label("Fit All", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
                }
                .help("Zoom to show all places")
                .disabled(places.isEmpty)
            }
            .labelStyle(.iconOnly)
            .padding(8)
            .floatingPanel(RoundedRectangle(cornerRadius: 14, style: .continuous))

            Label("\(places.count) \(places.count == 1 ? "place" : "places") · \(media) photos/videos",
                  systemImage: "mappin.and.ellipse")
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentTransition(.numericText())
                .animation(.ui(reduceMotion), value: places.count)
                .floatingPanel(Capsule())
        }
    }

    // MARK: Helpers

    /// Starts playing `trip`: focuses it, turns routes on and begins the fly-through.
    private func play(_ trip: Trip) {
        PerfLog.event("MAP", "play trip=\(trip.id) stops=\(trip.stops.count)")
        model.settings.showRoute = true
        player.start(trip, model: model)
        model.focusTrip(trip)
    }

    private func handlePlayRequest() {
        guard let id = requests.pending else { return }
        requests.pending = nil
        guard let trip = model.trips.first(where: { $0.id == id }) else { return }
        play(trip)
    }

    private func fit(coordinates: [Coordinate], animated: Bool, duration: Double = 0.6) {
        guard let minLat = coordinates.map(\.latitude).min(), let maxLat = coordinates.map(\.latitude).max(),
              let minLon = coordinates.map(\.longitude).min(), let maxLon = coordinates.map(\.longitude).max() else { return }
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: max((maxLat - minLat) * 1.4, 0.05),
                                   longitudeDelta: max((maxLon - minLon) * 1.4, 0.05)))
        if animated {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: duration)) { position = .region(region) }
        } else {
            position = .region(region)
        }
    }

    private func fit(_ places: [PlaceSummary], animated: Bool) {
        guard let region = Self.region(for: places) else { return }
        if animated {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.6)) { position = .region(region) }
        } else {
            position = .region(region)
        }
    }

    static func region(for places: [PlaceSummary]) -> MKCoordinateRegion? {
        guard let first = places.first else { return nil }
        var minLat = first.latitude, maxLat = first.latitude
        var minLon = first.longitude, maxLon = first.longitude
        for p in places {
            minLat = min(minLat, p.latitude); maxLat = max(maxLat, p.latitude)
            minLon = min(minLon, p.longitude); maxLon = max(maxLon, p.longitude)
        }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        let latSpan = min(max((maxLat - minLat) * 1.35, 0.05), 170)
        let lonSpan = min(max((maxLon - minLon) * 1.35, 0.05), 350)
        return MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: latSpan, longitudeDelta: lonSpan))
    }
}

/// One marker per place. Its own MapContent with plain-value inputs, so SwiftUI skips the
/// (expensive, ~0.1 ms per marker) marker diff when the map redraws for anything else.
private struct PlaceMarkers: MapContent {
    let places: [PlaceSummary]
    let style: MarkerStyle
    let maxCount: Int
    let covers: [Int64: String]
    let focusedPlaces: Set<Int64>?
    let selectedID: Int64?

    var body: some MapContent {
        ForEach(places, id: \.id) { place in
            let coord = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
            let isSelected = place.id == selectedID
            let faded = focusedPlaces.map { !$0.contains(place.id) } ?? false
            switch style {
            case .pins:
                if let cover = covers[place.id] {
                    Annotation(Self.title(for: place), coordinate: coord, anchor: .bottom) {
                        CoverMarker(path: cover, isSelected: isSelected)
                            .opacity(faded ? 0.4 : 1)
                    }
                    .tag(place.id)
                } else {
                    Marker(Self.title(for: place), systemImage: "camera.fill", coordinate: coord)
                        .tint(isSelected ? .red : (faded ? .gray.opacity(0.5) : .blue))
                        .tag(place.id)
                }
            case .dots:
                Annotation(Self.title(for: place), coordinate: coord, anchor: .center) {
                    PlaceDot(count: place.mediaCount, maxCount: maxCount, isSelected: isSelected)
                        .opacity(faded ? 0.35 : 1)
                }
                .tag(place.id)
            }
        }
    }

    static func title(for place: PlaceSummary) -> String {
        if let name = place.name, !name.isEmpty { return name }
        return String(format: "%.2f, %.2f · %@", place.latitude, place.longitude, MonthFormat.short(place.month))
    }
}

/// Lightweight circle marker; area scales with media count.
private struct PlaceDot: View {
    let count: Int
    let maxCount: Int
    let isSelected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let t = sqrt(Double(max(count, 1)) / Double(maxCount))
        let size = 8 + 18 * t
        Circle()
            .fill((isSelected ? Color.red : Color.blue).opacity(0.65))
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: isSelected ? 2 : 1))
            .frame(width: size, height: size)
            .scaleEffect(isSelected ? 1.3 : 1)
            .animation(.ui(reduceMotion, 0.18), value: isSelected)
    }
}

private struct EmptyMapState: View {
    let hasLibrary: Bool
    let isScanning: Bool

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: hasLibrary ? "line.3.horizontal.decrease.circle" : "map")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text(hasLibrary ? "No places match the filter" : (isScanning ? "Scanning your photos…" : "No places yet"))
                .font(.title3.weight(.semibold))
            Text(hasLibrary
                 ? "Clear the year or month filter in the sidebar to see your places."
                 : "Add a folder of photos and videos with File ▸ Add Folder…\nGeotagged items appear here as places you visited.")
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(maxWidth: 380)
        .floatingPanel(RoundedRectangle(cornerRadius: 20, style: .continuous), shadow: 0)
    }
}

/// Round photo marker for places with a cover photo (pin-like, with a pointer at the bottom).
struct CoverMarker: View {
    let path: String
    let isSelected: Bool

    var body: some View {
        VStack(spacing: -2) {
            CoverImage(path: path, pixels: 96)
                .frame(width: isSelected ? 46 : 36, height: isSelected ? 46 : 36)
                .clipShape(Circle())
                .overlay(Circle().stroke(isSelected ? Color.red : .white, lineWidth: isSelected ? 3 : 2.5))
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            Image(systemName: "triangle.fill")
                .font(.system(size: 8))
                .rotationEffect(.degrees(180))
                .foregroundStyle(isSelected ? Color.red : .white)
                .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
        }
        .animation(.easeOut(duration: 0.15), value: isSelected)
    }
}
