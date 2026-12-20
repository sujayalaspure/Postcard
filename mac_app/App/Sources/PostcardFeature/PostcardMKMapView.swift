import AppCore
import AppKit
import GalleryFeature
import MapKit
import QuartzCore
import SwiftUI
import TLEModels
import TLEStore

// MARK: - Zoom & Style Helpers

public enum PostcardMapZoomRequest: Equatable, Sendable {
    case fitPlaces([PlaceSummary])
    case fitCoordinates([Coordinate])
    case focusPlace(PlaceSummary)
    case focusCoordinate(Coordinate, distanceMeters: Double)

    public var idKey: String {
        switch self {
        case .fitPlaces(let places):
            return "fitPlaces:\(places.count):\(places.first?.id ?? 0):\(places.last?.id ?? 0)"
        case .fitCoordinates(let coords):
            return "fitCoords:\(coords.count):\(coords.first?.latitude ?? 0):\(coords.last?.longitude ?? 0)"
        case .focusPlace(let p):
            return "focusPlace:\(p.id)"
        case .focusCoordinate(let c, let d):
            return "focusCoord:\(c.latitude):\(c.longitude):\(d)"
        }
    }
}

public enum PostcardTripStyle {
    /// Combines Postcard palette with V1 TripStyle hues for distinct trip and day-leg coloring.
    public static let tripPalette: [NSColor] = [
        PostcardPalette.nsClay,
        NSColor(srgbRed: 0.93, green: 0.36, blue: 0.20, alpha: 1),
        NSColor(srgbRed: 0.05, green: 0.60, blue: 0.55, alpha: 1),
        PostcardPalette.nsRose,
        NSColor(srgbRed: 0.55, green: 0.27, blue: 0.85, alpha: 1),
        NSColor(srgbRed: 0.20, green: 0.45, blue: 0.90, alpha: 1),
        PostcardPalette.nsPlum,
        NSColor(srgbRed: 0.35, green: 0.65, blue: 0.20, alpha: 1),
    ]

    public static let dayPalette: [NSColor] = [
        PostcardPalette.nsClay,
        PostcardPalette.nsSunsetOrange,
        PostcardPalette.nsRose,
        NSColor(srgbRed: 0.05, green: 0.60, blue: 0.55, alpha: 1),
        PostcardPalette.nsPlum,
        NSColor(srgbRed: 0.20, green: 0.45, blue: 0.90, alpha: 1),
        NSColor(srgbRed: 0.93, green: 0.36, blue: 0.20, alpha: 1),
        NSColor(srgbRed: 0.35, green: 0.65, blue: 0.20, alpha: 1),
    ]

    public static func nsColor(_ trip: Trip) -> NSColor {
        tripPalette[abs(trip.colorIndex) % tripPalette.count]
    }

    public static func color(_ trip: Trip) -> Color {
        Color(nsColor: nsColor(trip))
    }

    public static func dayNSColor(dayIndex: Int) -> NSColor {
        dayPalette[abs(dayIndex) % dayPalette.count]
    }

    public static func dayColor(dayIndex: Int) -> Color {
        Color(nsColor: dayNSColor(dayIndex: dayIndex))
    }
}

public enum PostcardRouteGeometry {
    /// Gentle quadratic Bezier arc between two coordinates (equirectangular local projection).
    public static func arc(
        _ a: Coordinate,
        _ b: Coordinate,
        bow: Double = 0.16,
        samples: Int = 16
    ) -> [CLLocationCoordinate2D] {
        let k = max(cos((a.latitude + b.latitude) / 2 * .pi / 180), 0.05)
        let ax = a.longitude * k
        let ay = a.latitude
        var bx = b.longitude * k
        if bx - ax > 180 * k { bx -= 360 * k } else if ax - bx > 180 * k { bx += 360 * k }
        let by = b.latitude
        let dx = bx - ax
        let dy = by - ay
        let length = (dx * dx + dy * dy).squareRoot()
        guard length > 1e-6 else {
            return [CLLocationCoordinate2D(latitude: a.latitude, longitude: a.longitude)]
        }
        let cx = (ax + bx) / 2 - dy / length * length * bow
        let cy = (ay + by) / 2 + dx / length * length * bow
        return (0...samples).map { i in
            let t = Double(i) / Double(samples)
            let x = (1 - t) * (1 - t) * ax + 2 * (1 - t) * t * cx + t * t * bx
            let y = (1 - t) * (1 - t) * ay + 2 * (1 - t) * t * cy + t * t * by
            var lon = x / k
            if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
            return CLLocationCoordinate2D(latitude: y, longitude: lon)
        }
    }

    /// Splits a trip's route into day-colored segments in visit order.
    public static func daySegments(for trip: Trip) -> [(dayIndex: Int, dayKey: String, coordinates: [CLLocationCoordinate2D])] {
        guard trip.stops.count >= 2 else { return [] }
        var dayToIndex: [String: Int] = [:]
        var segments: [(dayIndex: Int, dayKey: String, coordinates: [CLLocationCoordinate2D])] = []

        for i in 1..<trip.stops.count {
            let prev = trip.stops[i - 1]
            let curr = trip.stops[i]
            let dayKey = String(curr.arrived.prefix(10))
            let dayIndex: Int
            if let existing = dayToIndex[dayKey] {
                dayIndex = existing
            } else {
                dayIndex = dayToIndex.count
                dayToIndex[dayKey] = dayIndex
            }
            let coords = arc(prev.coordinate, curr.coordinate)
            if let last = segments.last, last.dayKey == dayKey {
                var merged = last.coordinates
                merged.append(contentsOf: coords.dropFirst())
                segments[segments.count - 1] = (dayIndex, dayKey, merged)
            } else {
                segments.append((dayIndex, dayKey, coords))
            }
        }
        return segments
    }

    public static func downsampledCoordinates(for route: ImportedRoute, maxPoints: Int = 1800) -> [CLLocationCoordinate2D] {
        let pts = route.points
        guard pts.count > maxPoints, maxPoints >= 2 else {
            return pts.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        }
        let step = Double(pts.count - 1) / Double(maxPoints - 1)
        var result: [CLLocationCoordinate2D] = []
        result.reserveCapacity(maxPoints)
        for i in 0..<(maxPoints - 1) {
            let idx = Int((Double(i) * step).rounded())
            let pt = pts[min(idx, pts.count - 1)]
            result.append(CLLocationCoordinate2D(latitude: pt.latitude, longitude: pt.longitude))
        }
        if let last = pts.last {
            result.append(CLLocationCoordinate2D(latitude: last.latitude, longitude: last.longitude))
        }
        return result
    }
}

// MARK: - Postcard Trip Player

public struct PostcardPlaybackStop: Identifiable, Sendable {
    public let id: Int
    public var tripIndex: Int
    public var placeIDs: [Int64]
    public var coordinate: Coordinate
    public var arrived: String
    public var left: String
}

public struct PostcardStopThumb: Identifiable, Hashable, Sendable {
    public let media: MediaSummary
    public var id: String { media.path }
    public var url: URL { URL(fileURLWithPath: media.path) }
    public var isVideo: Bool { media.kind == .video }
}

@MainActor
@Observable
public final class PostcardTripPlayer {
    public enum Phase: Sendable {
        case idle, overview, flying, dwelling, finished
    }

    public struct CameraDriver {
        public var fit: @MainActor ([Coordinate], Double) -> Void
        public var fly: @MainActor (MKMapCamera, Double) -> Void

        public init(
            fit: @escaping @MainActor ([Coordinate], Double) -> Void,
            fly: @escaping @MainActor (MKMapCamera, Double) -> Void
        ) {
            self.fit = fit
            self.fly = fly
        }
    }

    public var camera: CameraDriver?
    public private(set) var trip: Trip?
    public private(set) var stops: [PostcardPlaybackStop] = []
    public private(set) var index = 0
    public private(set) var phase: Phase = .idle
    public private(set) var isPaused = false
    public var speed: Double = 1
    public private(set) var dwellFraction = 0.0
    public private(set) var travelled: [CLLocationCoordinate2D] = []
    public private(set) var remaining: [CLLocationCoordinate2D] = []
    public private(set) var marker: CLLocationCoordinate2D?
    public private(set) var thumbs: [PostcardStopThumb] = []
    public var previewURL: URL?

    public var isActive: Bool { phase != .idle }
    public var currentStop: PostcardPlaybackStop? {
        guard phase != .idle && phase != .overview, stops.indices.contains(index) else { return nil }
        return stops[index]
    }
    public var overallProgress: Double {
        guard !stops.isEmpty else { return 0 }
        if phase == .finished { return 1 }
        let within = phase == .dwelling ? dwellFraction : 0
        return min((Double(index) + within) / Double(stops.count), 1)
    }

    @ObservationIgnored private var driver: Task<Void, Never>?
    @ObservationIgnored private var thumbTask: Task<Void, Never>?
    @ObservationIgnored private var warmTask: Task<Void, Never>?
    @ObservationIgnored private var model: AppModel?
    @ObservationIgnored private var path: [CLLocationCoordinate2D] = []
    @ObservationIgnored private var segmentOffsets: [Int] = []
    @ObservationIgnored private var progress = 0.0
    @ObservationIgnored private var arrived = false
    @ObservationIgnored private var placeNames: [Int64: String] = [:]
    @ObservationIgnored private var mediaCache: [Int64: [MediaSummary]] = [:]
    @ObservationIgnored private var pickedCache: [Int: [MediaSummary]] = [:]

    private static let dwellSeconds = 2.5
    private static let settleDistance = 5_000.0
    private static let maxStopThumbs = 6
    private static let maxCachedPlaces = 32
    private static let maxCachedStops = 64

    public init() {}

    public func start(_ trip: Trip, model: AppModel) {
        PerfLog.event("POSTCARD_PLAYER", "start trip=\(trip.id) rawStops=\(trip.stops.count)")
        cancelTasks()
        let compressed = Self.compress(trip)
        guard !compressed.isEmpty else { return }
        self.trip = trip
        self.model = model
        self.stops = compressed
        self.placeNames = model.places.reduce(into: [:]) { acc, p in
            if let name = p.name, !name.isEmpty { acc[p.id] = name }
        }
        pickedCache.removeAll(keepingCapacity: true)
        buildPath(trip)
        index = 0
        isPaused = false
        arrived = false
        dwellFraction = 0
        thumbs = []
        previewURL = nil
        setProgress(0)
        phase = .overview
        launch(from: 0, overview: true, fly: true, autoAdvance: true)
    }

    public func replay() {
        guard let trip, let model else { return }
        start(trip, model: model)
    }

    public func pause() {
        guard isActive, phase != .finished, !isPaused else { return }
        driver?.cancel()
        driver = nil
        isPaused = true
    }

    public func resume() {
        guard isActive, phase != .finished, isPaused else { return }
        isPaused = false
        launch(from: index, overview: false, fly: !arrived, autoAdvance: true)
    }

    public func togglePlayPause() {
        if phase == .finished { replay() } else if isPaused { resume() } else { pause() }
    }

    public var canGoBack: Bool { isActive && (phase == .finished || index > 0) }
    public var canGoForward: Bool { isActive && phase != .finished && index < stops.count - 1 }

    public func previous() {
        guard canGoBack else { return }
        go(to: phase == .finished ? stops.count - 1 : index - 1)
    }

    public func next() {
        guard canGoForward else { return }
        go(to: index + 1)
    }

    public func stop(restoreCamera: Bool = true) {
        let coordinates = trip?.coordinates ?? []
        cancelTasks()
        phase = .idle
        isPaused = false
        trip = nil
        stops = []
        thumbs = []
        marker = nil
        travelled = []
        remaining = []
        previewURL = nil
        if restoreCamera, !coordinates.isEmpty {
            camera?.fit(coordinates, 0.7)
        }
    }

    public func userInteracted() {
        guard isActive, phase != .finished, !isPaused, previewURL == nil else { return }
        pause()
    }

    public func preview(_ thumb: PostcardStopThumb) {
        pause()
        previewURL = thumb.url
    }

    public func handleKey(_ keyCode: UInt16) -> Bool {
        guard isActive else { return false }
        switch keyCode {
        case 49: togglePlayPause()
        case 123: previous()
        case 124: next()
        case 53: stop()
        default: return false
        }
        return true
    }

    public func note(for stop: PostcardPlaybackStop) -> String? {
        guard let model else { return nil }
        return stop.placeIDs.lazy.compactMap { model.annotation(for: $0)?.note }.first { !$0.isEmpty }
    }

    public func title(for stop: PostcardPlaybackStop) -> String {
        for id in stop.placeIDs {
            if let name = placeNames[id] { return name }
        }
        return String(format: "%.3f, %.3f", stop.coordinate.latitude, stop.coordinate.longitude)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.timeZone = TimeZone(identifier: "UTC")
        f.setLocalizedDateFormatFromTemplate("EEE d MMM yyyy HH:mm")
        return f
    }()

    private static let utcCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return c
    }()

    public func arrivalText(_ stop: PostcardPlaybackStop) -> String {
        guard let t = LocalDateTime(isoString: stop.arrived) else { return stop.arrived }
        let parts = DateComponents(year: t.year, month: t.month, day: t.day, hour: t.hour, minute: t.minute)
        guard let date = Self.utcCalendar.date(from: parts) else { return stop.arrived }
        return Self.dateFormatter.string(from: date)
    }

    public func thumbnail(for media: MediaSummary) async -> NSImage? {
        await ThumbnailLoader.shared.thumbnail(path: media.path, size: media.size, pixels: 192)?.image
    }

    // MARK: Private

    private func cancelTasks() {
        driver?.cancel(); driver = nil
        thumbTask?.cancel(); thumbTask = nil
        warmTask?.cancel(); warmTask = nil
    }

    private func go(to target: Int) {
        let wasPaused = isPaused
        thumbTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { thumbs = [] }
        index = target
        arrived = false
        phase = .flying
        launch(from: target, overview: false, fly: true, autoAdvance: !wasPaused)
    }

    private func launch(from start: Int, overview: Bool, fly: Bool, autoAdvance: Bool) {
        driver?.cancel()
        driver = Task { [weak self] in
            do { try await self?.run(from: start, overview: overview, fly: fly, autoAdvance: autoAdvance) } catch {}
        }
    }

    private func run(from start: Int, overview: Bool, fly: Bool, autoAdvance: Bool) async throws {
        guard let trip else { return }
        if overview {
            phase = .overview
            camera?.fit(trip.coordinates, 1.3)
            try await pause(seconds: 1.8)
        }
        var i = start
        var needsFlight = fly
        while i < stops.count {
            index = i
            if needsFlight { try await flight(to: i) }
            guard autoAdvance else {
                dwellFraction = 0
                phase = .dwelling
                return
            }
            phase = .dwelling
            try await dwell()
            i += 1
            needsFlight = true
        }
        finish()
    }

    private func finish() {
        guard let trip else { return }
        thumbTask?.cancel()
        withAnimation(.easeOut(duration: 0.25)) { thumbs = [] }
        phase = .finished
        isPaused = false
        setProgress(Double(max(0, trip.stops.count - 1)))
        marker = nil
        camera?.fit(trip.coordinates, 1.3)
    }

    private func pause(seconds: Double) async throws {
        try await Task.sleep(for: .seconds(seconds / max(speed, 0.1)))
    }

    private func dwell() async throws {
        while dwellFraction < 1 {
            try await Task.sleep(for: .milliseconds(100))
            dwellFraction = min(dwellFraction + 0.1 * speed / Self.dwellSeconds, 1)
        }
        dwellFraction = 0
    }

    private func flight(to i: Int) async throws {
        phase = .flying
        arrived = false
        dwellFraction = 0
        thumbTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { thumbs = [] }
        warm(stop: stops[i])

        let stop = stops[i]
        let from = i > 0 ? stops[i - 1] : nil
        let distanceKm = from.map { Self.distanceKm($0.coordinate, stop.coordinate) } ?? 0
        let base = i == 0 ? 1.3 : min(2.8, max(0.9, 0.8 + distanceKm / 420))
        let duration = base / max(speed, 0.1)
        let startProgress = progress
        let endProgress = Double(stop.tripIndex)

        let ticker = Task { [weak self] in
            let begin = Date()
            while !Task.isCancelled {
                let t = min(Date().timeIntervalSince(begin) / duration, 1)
                let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
                self?.setProgress(startProgress + (endProgress - startProgress) * eased)
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { ticker.cancel() }

        let settle = Self.camera(at: stop.coordinate, distance: Self.settleDistance)
        if let from, distanceKm > 15 {
            let mid = Coordinate(
                latitude: (from.coordinate.latitude + stop.coordinate.latitude) / 2,
                longitude: Self.midLongitude(from.coordinate.longitude, stop.coordinate.longitude)
            )
            let wideDistance = min(max(distanceKm * 1000 * 2.4, 40_000), 25_000_000)
            camera?.fly(Self.camera(at: mid, distance: wideDistance), duration * 0.5)
            try await Task.sleep(for: .seconds(duration * 0.5))
            camera?.fly(settle, duration * 0.5)
            try await Task.sleep(for: .seconds(duration * 0.5))
        } else {
            camera?.fly(settle, duration)
            try await Task.sleep(for: .seconds(duration))
        }
        ticker.cancel()
        setProgress(endProgress)
        arrived = true
        loadThumbs(for: stop)
    }

    private static func camera(at coordinate: Coordinate, distance: Double) -> MKMapCamera {
        let shift = distance * 0.08 / 111_320
        let lat = min(max(coordinate.latitude - shift, -80), 80)
        return MKMapCamera(
            lookingAtCenter: CLLocationCoordinate2D(latitude: lat, longitude: coordinate.longitude),
            fromDistance: distance,
            pitch: 0,
            heading: 0
        )
    }

    private static func midLongitude(_ a: Double, _ b: Double) -> Double {
        var d = b - a
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        var m = a + d / 2
        if m > 180 { m -= 360 } else if m < -180 { m += 360 }
        return m
    }

    private func buildPath(_ trip: Trip) {
        var points: [CLLocationCoordinate2D] = []
        var offsets = [0]
        for (a, b) in zip(trip.stops, trip.stops.dropFirst()) {
            let segment = PostcardRouteGeometry.arc(a.coordinate, b.coordinate)
            points.append(contentsOf: points.isEmpty ? segment : Array(segment.dropFirst()))
            offsets.append(max(points.count - 1, 0))
        }
        path = points
        segmentOffsets = offsets
    }

    private func setProgress(_ p: Double) {
        guard let trip else { return }
        progress = p
        guard path.count > 1, segmentOffsets.count >= 2 else {
            marker = stops.first.map { CLLocationCoordinate2D(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
            return
        }
        let maxLeg = segmentOffsets.count - 2
        let leg = min(max(Int(floor(p)), 0), maxLeg)
        let frac = min(max(p - Double(leg), 0), 1)
        let a = segmentOffsets[leg]
        let b = segmentOffsets[leg + 1]
        let idx = min(a + Int(round(Double(b - a) * frac)), path.count - 1)
        marker = path[idx]
        travelled = Array(path.prefix(idx + 1))
        remaining = Array(path.suffix(from: idx))
        _ = trip
    }

    private func loadThumbs(for stop: PostcardPlaybackStop) {
        thumbTask?.cancel()
        let stopID = stop.id
        thumbTask = Task {
            let picked = await pickMedia(for: stop)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                thumbs = picked.map { PostcardStopThumb(media: $0) }
            }
            for media in picked {
                if Task.isCancelled { return }
                _ = await ThumbnailLoader.shared.thumbnail(path: media.path, size: media.size, pixels: 192)
            }
            _ = stopID
        }
    }

    private func warm(stop: PostcardPlaybackStop) {
        warmTask?.cancel()
        warmTask = Task {
            let picked = await pickMedia(for: stop)
            for media in picked {
                if Task.isCancelled { return }
                _ = await ThumbnailLoader.shared.thumbnail(path: media.path, size: media.size, pixels: 192)
            }
        }
    }

    private func pickMedia(for stop: PostcardPlaybackStop) async -> [MediaSummary] {
        if let cached = pickedCache[stop.id] { return cached }
        guard let model else { return [] }
        var all: [MediaSummary] = []
        for id in stop.placeIDs {
            if let cached = mediaCache[id] {
                all.append(contentsOf: cached)
            } else {
                let loaded = await model.loadMedia(inPlace: id)
                if mediaCache.count >= Self.maxCachedPlaces {
                    mediaCache.removeAll(keepingCapacity: true)
                }
                mediaCache[id] = loaded
                all.append(contentsOf: loaded)
            }
        }
        let hiddenExts: Set<String> = ["insv", "insp"]
        let viewable = all.filter { !hiddenExts.contains(($0.path as NSString).pathExtension.lowercased()) }
        let online = await Task.detached(priority: .utility) {
            viewable.filter { FileManager.default.fileExists(atPath: $0.path) }
        }.value
        let chosen = Self.evenlySpaced(online, limit: Self.maxStopThumbs)
        if pickedCache.count >= Self.maxCachedStops {
            pickedCache.removeAll(keepingCapacity: true)
        }
        pickedCache[stop.id] = chosen
        return chosen
    }

    private static func evenlySpaced<T>(_ items: [T], limit: Int) -> [T] {
        guard items.count > limit, limit > 1 else { return Array(items.prefix(limit)) }
        let step = Double(items.count - 1) / Double(limit - 1)
        return (0..<limit).map { items[Int((Double($0) * step).rounded())] }
    }

    private static func compress(_ trip: Trip) -> [PostcardPlaybackStop] {
        var result: [PostcardPlaybackStop] = []
        for (i, stop) in trip.stops.enumerated() {
            if var last = result.last,
               last.placeIDs.contains(stop.placeID) || distanceKm(last.coordinate, stop.coordinate) < 1.0 {
                if !last.placeIDs.contains(stop.placeID) { last.placeIDs.append(stop.placeID) }
                last.left = stop.left
                result[result.count - 1] = last
            } else {
                result.append(PostcardPlaybackStop(
                    id: result.count,
                    tripIndex: i,
                    placeIDs: [stop.placeID],
                    coordinate: stop.coordinate,
                    arrived: stop.arrived,
                    left: stop.left
                ))
            }
        }
        return result
    }

    private static func distanceKm(_ a: Coordinate, _ b: Coordinate) -> Double {
        let r = 6371.0088
        let p1 = a.latitude * .pi / 180
        let p2 = b.latitude * .pi / 180
        let dp = p2 - p1
        let dl = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }
}

// MARK: - PostcardMKMapView (NSViewRepresentable)

public struct PostcardMKMapView: NSViewRepresentable {
    public let places: [PlaceSummary]
    public let placeGPSMap: [Int64: PlaceGPSBreakdown]
    public let placeCoverPaths: [Int64: String]
    public let markerStyle: MarkerStyle
    public let trips: [Trip]
    public let focusedTrip: Trip?
    public let showRoute: Bool
    public let importedRoutes: [ImportedRoute]
    public let selectedPlaceID: Int64?
    public let activeZone: MapZoneBounds?
    public let isSelectingZone: Bool
    public let mediaKind: MediaKindFilter
    public let includeInferred: Bool
    public let yearMonthFilter: PlaceFilter
    public let storeURL: URL?
    public let sharedStore: LibraryStore?
    public let tripPlayer: PostcardTripPlayer
    public let zoomRequest: PostcardMapZoomRequest?
    public let onConsumeZoomRequest: () -> Void
    public let onSelectPlace: (PlaceSummary) -> Void
    public let onSelectCluster: ([PlaceSummary]) -> Void
    public let onSelectMediaMarker: (MapMediaPoint) -> Void
    public let onSelectMediaCluster: ([MapMediaPoint]) -> Void
    public let onClearSelection: () -> Void
    public let onZoneSelected: (MapZoneBounds) -> Void
    public let onCancelZoneSelection: () -> Void

    public init(
        places: [PlaceSummary],
        placeGPSMap: [Int64: PlaceGPSBreakdown],
        placeCoverPaths: [Int64: String],
        markerStyle: MarkerStyle,
        trips: [Trip],
        focusedTrip: Trip?,
        showRoute: Bool,
        importedRoutes: [ImportedRoute],
        selectedPlaceID: Int64?,
        activeZone: MapZoneBounds?,
        isSelectingZone: Bool,
        mediaKind: MediaKindFilter,
        includeInferred: Bool,
        yearMonthFilter: PlaceFilter,
        storeURL: URL?,
        sharedStore: LibraryStore? = nil,
        tripPlayer: PostcardTripPlayer,
        zoomRequest: PostcardMapZoomRequest?,
        onConsumeZoomRequest: @escaping () -> Void,
        onSelectPlace: @escaping (PlaceSummary) -> Void,
        onSelectCluster: @escaping ([PlaceSummary]) -> Void,
        onSelectMediaMarker: @escaping (MapMediaPoint) -> Void,
        onSelectMediaCluster: @escaping ([MapMediaPoint]) -> Void,
        onClearSelection: @escaping () -> Void,
        onZoneSelected: @escaping (MapZoneBounds) -> Void,
        onCancelZoneSelection: @escaping () -> Void
    ) {
        self.places = places
        self.placeGPSMap = placeGPSMap
        self.placeCoverPaths = placeCoverPaths
        self.markerStyle = markerStyle
        self.trips = trips
        self.focusedTrip = focusedTrip
        self.showRoute = showRoute
        self.importedRoutes = importedRoutes
        self.selectedPlaceID = selectedPlaceID
        self.activeZone = activeZone
        self.isSelectingZone = isSelectingZone
        self.mediaKind = mediaKind
        self.includeInferred = includeInferred
        self.yearMonthFilter = yearMonthFilter
        self.storeURL = storeURL
        self.sharedStore = sharedStore
        self.tripPlayer = tripPlayer
        self.zoomRequest = zoomRequest
        self.onConsumeZoomRequest = onConsumeZoomRequest
        self.onSelectPlace = onSelectPlace
        self.onSelectCluster = onSelectCluster
        self.onSelectMediaMarker = onSelectMediaMarker
        self.onSelectMediaCluster = onSelectMediaCluster
        self.onClearSelection = onClearSelection
        self.onZoneSelected = onZoneSelected
        self.onCancelZoneSelection = onCancelZoneSelection
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeNSView(context: Context) -> PostcardMapHostView {
        let host = PostcardMapHostView()
        let mapView = host.mapView
        mapView.mapType = .standard
        mapView.pointOfInterestFilter = .excludingAll
        mapView.showsCompass = true
        mapView.showsScale = true
        mapView.showsZoomControls = true
        mapView.isPitchEnabled = true
        mapView.isRotateEnabled = true
        mapView.delegate = context.coordinator

        mapView.register(
            PlaceMarkerAnnotationView.self,
            forAnnotationViewWithReuseIdentifier: PlaceMarkerAnnotationView.reuseIdentifier
        )
        mapView.register(
            MediaMarkerAnnotationView.self,
            forAnnotationViewWithReuseIdentifier: MediaMarkerAnnotationView.reuseIdentifier
        )
        mapView.register(
            PlaceClusterAnnotationView.self,
            forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier
        )
        mapView.register(
            StopBadgeAnnotationView.self,
            forAnnotationViewWithReuseIdentifier: StopBadgeAnnotationView.reuseIdentifier
        )
        mapView.register(
            PlaybackMarkerAnnotationView.self,
            forAnnotationViewWithReuseIdentifier: PlaybackMarkerAnnotationView.reuseIdentifier
        )

        context.coordinator.attach(host: host)
        return host
    }

    public func updateNSView(_ host: PostcardMapHostView, context: Context) {
        context.coordinator.update(from: self, host: host)
    }
}

// MARK: - Two-finger zoom

/// Two-finger scroll zooms around the cursor (pinch still works); dragging pans, which is what a
/// three-finger drag sends when macOS "Three-finger drag" is on.
public final class PostcardZoomMapView: MKMapView {
    /// Remaining zoom (natural log of the distance factor) still to apply, eased in once per frame.
    private var pendingLogZoom = 0.0
    private var anchorPoint = CGPoint.zero
    private var link: CADisplayLink?

    public override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        let dy = Double(event.scrollingDeltaY)
        guard dy != 0 else { return }
        pendingLogZoom -= dy * (event.hasPreciseScrollingDeltas ? 0.012 : 0.06)
        anchorPoint = convert(event.locationInWindow, from: nil)
        if link == nil {
            let l = displayLink(target: self, selector: #selector(step(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    @objc private func step(_ displayLink: CADisplayLink) {
        var part = pendingLogZoom * 0.35
        if abs(pendingLogZoom) < 1e-4 { part = pendingLogZoom }
        pendingLogZoom -= part
        if part != 0 { applyZoom(exp(part)) }
        if pendingLogZoom == 0 {
            displayLink.invalidate()
            link = nil
        }
    }

    /// Scales the camera distance and keeps the point under the cursor fixed.
    private func applyZoom(_ factor: Double) {
        guard let cam = camera.copy() as? MKMapCamera else { return }
        let anchor = convert(anchorPoint, toCoordinateFrom: self)
        let distance = min(max(cam.centerCoordinateDistance * factor, 150), 3.0e7)
        let f = distance / cam.centerCoordinateDistance
        let lat = anchor.latitude + (cam.centerCoordinate.latitude - anchor.latitude) * f
        let lon = anchor.longitude + (cam.centerCoordinate.longitude - anchor.longitude) * f
        cam.centerCoordinate = CLLocationCoordinate2D(latitude: min(max(lat, -85), 85), longitude: min(max(lon, -179.9), 179.9))
        cam.centerCoordinateDistance = distance
        setCamera(cam, animated: false)
    }
}

// MARK: - Host View & Select Zone Overlay

public final class PostcardMapHostView: NSView {
    let mapView = PostcardZoomMapView()
    let zoneOverlay = ZoneDragOverlayView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        mapView.translatesAutoresizingMaskIntoConstraints = false
        zoneOverlay.translatesAutoresizingMaskIntoConstraints = false
        zoneOverlay.isHidden = true

        addSubview(mapView)
        addSubview(zoneOverlay)

        NSLayoutConstraint.activate([
            mapView.leadingAnchor.constraint(equalTo: leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: trailingAnchor),
            mapView.topAnchor.constraint(equalTo: topAnchor),
            mapView.bottomAnchor.constraint(equalTo: bottomAnchor),

            zoneOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            zoneOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            zoneOverlay.topAnchor.constraint(equalTo: topAnchor),
            zoneOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class ZoneDragOverlayView: NSView {
    var onZoneRect: ((NSRect) -> Void)?
    var onCancel: (() -> Void)?

    private var dragStart: NSPoint?
    private var dragCurrent: NSPoint?

    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        dragStart = pt
        dragCurrent = pt
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragCurrent = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStart = nil
            dragCurrent = nil
            needsDisplay = true
        }
        guard let start = dragStart else { return }
        let end = convert(event.locationInWindow, from: nil)
        let rect = NSRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        guard rect.width >= 10, rect.height >= 10 else { return }
        onZoneRect?(rect)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            dragStart = nil
            dragCurrent = nil
            needsDisplay = true
            onCancel?()
            return
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.black.withAlphaComponent(0.08).setFill()
        bounds.fill()

        guard let start = dragStart, let current = dragCurrent else { return }
        let rect = NSRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        PostcardPalette.nsSunsetOrange.withAlphaComponent(0.18).setFill()
        path.fill()

        PostcardPalette.nsSunsetOrange.setStroke()
        path.lineWidth = 2
        let pattern: [CGFloat] = [6, 4]
        path.setLineDash(pattern, count: 2, phase: 0)
        path.stroke()
    }
}

// MARK: - Annotations & Overlays

final class PlaceMapAnnotation: NSObject, MKAnnotation {
    let place: PlaceSummary
    var gpsBreakdown: PlaceGPSBreakdown
    var coverPath: String?
    var markerStyle: MarkerStyle
    var maxCount: Int
    var isFocused: Bool
    var isSelectedPlace: Bool

    dynamic var coordinate: CLLocationCoordinate2D

    init(
        place: PlaceSummary,
        gpsBreakdown: PlaceGPSBreakdown,
        coverPath: String?,
        markerStyle: MarkerStyle,
        maxCount: Int,
        isFocused: Bool,
        isSelectedPlace: Bool
    ) {
        self.place = place
        self.gpsBreakdown = gpsBreakdown
        self.coverPath = coverPath
        self.markerStyle = markerStyle
        self.maxCount = maxCount
        self.isFocused = isFocused
        self.isSelectedPlace = isSelectedPlace
        self.coordinate = CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
        super.init()
    }

    var title: String? {
        if let name = place.name, !name.isEmpty { return name }
        return String(format: "%.2f, %.2f", place.latitude, place.longitude)
    }

    var subtitle: String? {
        "\(gpsBreakdown.totalCount > 0 ? gpsBreakdown.totalCount : place.mediaCount) items"
    }
}

final class MediaMapAnnotation: NSObject, MKAnnotation {
    let point: MapMediaPoint
    var isSelectedItem: Bool
    dynamic var coordinate: CLLocationCoordinate2D

    init(point: MapMediaPoint, isSelectedItem: Bool) {
        self.point = point
        self.isSelectedItem = isSelectedItem
        self.coordinate = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
        super.init()
    }

    var title: String? { (point.path as NSString).lastPathComponent }
}

final class StopBadgeAnnotation: NSObject, MKAnnotation {
    let stopID: Int64
    let labelText: String
    let isStart: Bool
    let color: NSColor
    dynamic var coordinate: CLLocationCoordinate2D

    init(stopID: Int64, labelText: String, isStart: Bool, color: NSColor, coordinate: CLLocationCoordinate2D) {
        self.stopID = stopID
        self.labelText = labelText
        self.isStart = isStart
        self.color = color
        self.coordinate = coordinate
        super.init()
    }
}

final class PlaybackMarkerAnnotation: NSObject, MKAnnotation {
    var color: NSColor
    dynamic var coordinate: CLLocationCoordinate2D

    init(color: NSColor, coordinate: CLLocationCoordinate2D) {
        self.color = color
        self.coordinate = coordinate
        super.init()
    }
}

final class StyledRoutePolyline: MKPolyline {
    var strokeColor: NSColor = PostcardPalette.nsClay
    var lineWidth: CGFloat = 3.5
    var strokeAlpha: CGFloat = 0.9
    var dashPattern: [NSNumber]?
}

final class ZoneSelectionPolygon: MKPolygon {}

// MARK: - Coordinator

extension PostcardMKMapView {
    @MainActor
    public final class Coordinator: NSObject, MKMapViewDelegate {
        private static let detailZoomLatDeltaThreshold: CLLocationDegrees = 0.08
        private static let clusterMediaThreshold: CLLocationDegrees = 0.012
        private static let maxVisibleMediaMarkers = 120

        private var parent: PostcardMKMapView
        private weak var host: PostcardMapHostView?
        private weak var mapView: MKMapView?

        private var didInitialFit = false
        private var isApplyingProgrammaticCamera = false
        private var lastHandledZoomKey: String?
        private var lastOverlaySignature = ""
        private var lastPlaybackOverlaySignature = ""
        private var lastStopBadgeSignature = ""
        private var showingMediaMarkers = false

        private var placeAnnotationsByID: [Int64: PlaceMapAnnotation] = [:]
        private var mediaAnnotationsByID: [Int64: MediaMapAnnotation] = [:]
        private var stopBadgeAnnotations: [StopBadgeAnnotation] = []
        private var playbackMarkerAnnotation: PlaybackMarkerAnnotation?

        private var mediaFetchTask: Task<Void, Never>?
        private struct MediaQueryKey: Equatable {
            var minLatQ: Int64
            var maxLatQ: Int64
            var minLonQ: Int64
            var maxLonQ: Int64
            var filter: MediaGridFilter
        }
        private var lastMediaQueryKey: MediaQueryKey?
        private var isHandlingProgrammaticSelect = false

        init(parent: PostcardMKMapView) {
            self.parent = parent
            super.init()
        }

        func attach(host: PostcardMapHostView) {
            self.host = host
            self.mapView = host.mapView

            host.zoneOverlay.onZoneRect = { [weak self] rect in
                guard let self, let mapView = self.mapView else { return }
                let region = mapView.convert(rect, toRegionFrom: mapView)
                let minLat = max(-90, region.center.latitude - region.span.latitudeDelta / 2)
                let maxLat = min(90, region.center.latitude + region.span.latitudeDelta / 2)
                let minLon = max(-180, region.center.longitude - region.span.longitudeDelta / 2)
                let maxLon = min(180, region.center.longitude + region.span.longitudeDelta / 2)
                self.parent.onZoneSelected(MapZoneBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon))
            }
            host.zoneOverlay.onCancel = { [weak self] in
                self?.parent.onCancelZoneSelection()
            }

            parent.tripPlayer.camera = PostcardTripPlayer.CameraDriver(
                fit: { [weak self] coords, duration in
                    self?.fit(coordinates: coords, animated: duration > 0)
                },
                fly: { [weak self] cam, duration in
                    self?.flyCamera(cam, duration: duration)
                }
            )
        }

        func update(from newParent: PostcardMKMapView, host: PostcardMapHostView) {
            let start = ContinuousClock.now
            let prev = self.parent
            self.parent = newParent
            self.host = host
            self.mapView = host.mapView

            host.zoneOverlay.isHidden = !newParent.isSelectingZone
            if newParent.isSelectingZone {
                host.window?.makeFirstResponder(host.zoneOverlay)
            }

            // Keep TripPlayer CameraDriver attached.
            if newParent.tripPlayer.camera == nil {
                newParent.tripPlayer.camera = PostcardTripPlayer.CameraDriver(
                    fit: { [weak self] coords, duration in
                        self?.fit(coordinates: coords, animated: duration > 0)
                    },
                    fly: { [weak self] cam, duration in
                        self?.flyCamera(cam, duration: duration)
                    }
                )
            }

            // Initial fit once places arrive.
            if !didInitialFit && !newParent.places.isEmpty {
                didInitialFit = true
                fit(places: newParent.places, animated: false)
            }

            // Handle explicit zoom requests.
            if let req = newParent.zoomRequest {
                if req.idKey != lastHandledZoomKey {
                    lastHandledZoomKey = req.idKey
                    applyZoomRequest(req)
                    DispatchQueue.main.async { newParent.onConsumeZoomRequest() }
                }
            } else {
                lastHandledZoomKey = nil  // so pressing Fit again (same key) still works
            }

            // Sync annotations according to current zoom tier.
            syncAnnotations(placesChanged: newParent.places != prev.places
                || newParent.placeGPSMap != prev.placeGPSMap
                || newParent.placeCoverPaths != prev.placeCoverPaths
                || newParent.markerStyle != prev.markerStyle
                || newParent.selectedPlaceID != prev.selectedPlaceID
                || newParent.focusedTrip?.id != prev.focusedTrip?.id)

            // Sync route + zone + playback overlays.
            syncOverlays()
            syncStopBadgesAndPlaybackMarker()

            // Re-query viewport-capped media markers if zoomed in and filter changed.
            let filterChanged = newParent.mediaKind != prev.mediaKind
                || newParent.includeInferred != prev.includeInferred
                || newParent.yearMonthFilter != prev.yearMonthFilter
            if filterChanged && showingMediaMarkers {
                scheduleViewportMediaRefresh(immediate: true)
            }

            PerfLog.recordIfSlow(
                "PostcardMKMapView.updateNSView",
                since: start,
                slowMs: 16,
                detail: "places=\(newParent.places.count) mediaMarkers=\(mediaAnnotationsByID.count)"
            )
        }

        // MARK: - Camera Helpers

        private func applyZoomRequest(_ req: PostcardMapZoomRequest) {
            switch req {
            case .fitPlaces(let places):
                fit(places: places, animated: true)
            case .fitCoordinates(let coords):
                fit(coordinates: coords, animated: true)
            case .focusPlace(let place):
                focus(coordinate: Coordinate(latitude: place.latitude, longitude: place.longitude), distanceMeters: 25_000)
            case .focusCoordinate(let coord, let distance):
                focus(coordinate: coord, distanceMeters: distance)
            }
        }

        private func fit(places: [PlaceSummary], animated: Bool) {
            let coords = places.map { Coordinate(latitude: $0.latitude, longitude: $0.longitude) }
            fit(coordinates: coords, animated: animated)
        }

        private func fit(coordinates: [Coordinate], animated: Bool) {
            guard let mapView, let first = coordinates.first else { return }
            var minLat = first.latitude, maxLat = first.latitude
            var minLon = first.longitude, maxLon = first.longitude
            for c in coordinates {
                minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
                minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
            }
            let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
            let latDelta = min(max((maxLat - minLat) * 1.35, 0.04), 160)
            let lonDelta = min(max((maxLon - minLon) * 1.35, 0.04), 340)
            let region = MKCoordinateRegion(
                center: center,
                span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta)
            )
            isApplyingProgrammaticCamera = true
            mapView.setRegion(region, animated: animated)
            DispatchQueue.main.asyncAfter(deadline: .now() + (animated ? 0.45 : 0.05)) { [weak self] in
                self?.isApplyingProgrammaticCamera = false
            }
        }

        private func focus(coordinate: Coordinate, distanceMeters: Double) {
            let cam = MKMapCamera(
                lookingAtCenter: CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude),
                fromDistance: max(distanceMeters, 1500),
                pitch: 0,
                heading: 0
            )
            flyCamera(cam, duration: 0.45)
        }

        private func flyCamera(_ cam: MKMapCamera, duration: Double) {
            guard let mapView else { return }
            isApplyingProgrammaticCamera = true
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = max(duration, 0.1)
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                mapView.setCamera(cam, animated: true)
            } completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.isApplyingProgrammaticCamera = false
                }
            }
        }

        // MARK: - Annotation Sync & Zoom Tiers

        private func isZoomedInForMediaMarkers() -> Bool {
            guard let mapView else { return false }
            return !parent.tripPlayer.isActive
                && mapView.region.span.latitudeDelta <= Self.detailZoomLatDeltaThreshold
        }

        private func syncAnnotations(placesChanged: Bool) {
            guard let mapView else { return }
            let useMediaTier = isZoomedInForMediaMarkers() && !mediaAnnotationsByID.isEmpty
            showingMediaMarkers = useMediaTier

            if useMediaTier {
                if !placeAnnotationsByID.isEmpty {
                    mapView.removeAnnotations(Array(placeAnnotationsByID.values))
                    placeAnnotationsByID.removeAll()
                }
                return
            }

            if !mediaAnnotationsByID.isEmpty {
                mapView.removeAnnotations(Array(mediaAnnotationsByID.values))
                mediaAnnotationsByID.removeAll()
            }

            guard placesChanged || placeAnnotationsByID.count != parent.places.count else { return }

            let places = parent.places
            let maxCount = max(places.max(by: { $0.mediaCount < $1.mediaCount })?.mediaCount ?? 1, 1)
            let focusedIDs = parent.showRoute ? parent.focusedTrip?.placeIDs : nil
            let targetIDs = Set(places.map(\.id))

            // Style switch changes clustering, which MapKit only picks up on re-add.
            if let anyExisting = placeAnnotationsByID.values.first, anyExisting.markerStyle != parent.markerStyle {
                mapView.removeAnnotations(Array(placeAnnotationsByID.values))
                placeAnnotationsByID.removeAll()
            }

            // Remove deleted/filtered-out places.
            let toRemove = placeAnnotationsByID.filter { !targetIDs.contains($0.key) }
            if !toRemove.isEmpty {
                mapView.removeAnnotations(Array(toRemove.values))
                for id in toRemove.keys { placeAnnotationsByID.removeValue(forKey: id) }
            }

            var toAdd: [PlaceMapAnnotation] = []
            for place in places {
                let breakdown = parent.placeGPSMap[place.id] ?? PlaceGPSBreakdown(
                    totalCount: place.mediaCount,
                    exactCount: place.mediaCount,
                    inferredCount: 0,
                    photoCount: place.photoCount,
                    videoCount: place.videoCount
                )
                let cover = parent.placeCoverPaths[place.id]
                let focused = focusedIDs.map { $0.contains(place.id) } ?? true
                let selected = parent.selectedPlaceID == place.id

                if let existing = placeAnnotationsByID[place.id] {
                    let changed = existing.gpsBreakdown != breakdown
                        || existing.coverPath != cover
                        || existing.markerStyle != parent.markerStyle
                        || existing.maxCount != maxCount
                        || existing.isFocused != focused
                        || existing.isSelectedPlace != selected
                    if changed {
                        existing.gpsBreakdown = breakdown
                        existing.coverPath = cover
                        existing.markerStyle = parent.markerStyle
                        existing.maxCount = maxCount
                        existing.isFocused = focused
                        existing.isSelectedPlace = selected
                        if let view = mapView.view(for: existing) as? PlaceMarkerAnnotationView {
                            view.configure(with: existing)
                        }
                    }
                } else {
                    let ann = PlaceMapAnnotation(
                        place: place,
                        gpsBreakdown: breakdown,
                        coverPath: cover,
                        markerStyle: parent.markerStyle,
                        maxCount: maxCount,
                        isFocused: focused,
                        isSelectedPlace: selected
                    )
                    placeAnnotationsByID[place.id] = ann
                    toAdd.append(ann)
                }
            }
            if !toAdd.isEmpty {
                mapView.addAnnotations(toAdd)
            }
        }

        private func scheduleViewportMediaRefresh(immediate: Bool = false) {
            guard let mapView, (parent.sharedStore != nil || parent.storeURL != nil) else { return }
            let sharedStore = parent.sharedStore
            let storeURL = parent.storeURL
            guard !parent.tripPlayer.isActive,
                  mapView.region.span.latitudeDelta <= Self.detailZoomLatDeltaThreshold else {
                mediaFetchTask?.cancel()
                if !mediaAnnotationsByID.isEmpty {
                    mapView.removeAnnotations(Array(mediaAnnotationsByID.values))
                    mediaAnnotationsByID.removeAll()
                    showingMediaMarkers = false
                    syncAnnotations(placesChanged: true)
                }
                return
            }

            let r = mapView.region
            let minLat = max(-90, r.center.latitude - r.span.latitudeDelta * 0.6)
            let maxLat = min(90, r.center.latitude + r.span.latitudeDelta * 0.6)
            let minLon = max(-180, r.center.longitude - r.span.longitudeDelta * 0.6)
            let maxLon = min(180, r.center.longitude + r.span.longitudeDelta * 0.6)
            let bounds = MapZoneBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
            let filter = MediaGridFilter(
                years: parent.yearMonthFilter.years,
                months: parent.yearMonthFilter.months,
                kind: parent.mediaKind,
                includeHidden: false,
                gpsFilter: parent.includeInferred ? .all : .realOnly
            )
            let key = MediaQueryKey(
                minLatQ: Int64((minLat * 1000).rounded()),
                maxLatQ: Int64((maxLat * 1000).rounded()),
                minLonQ: Int64((minLon * 1000).rounded()),
                maxLonQ: Int64((maxLon * 1000).rounded()),
                filter: filter
            )
            if key == lastMediaQueryKey && !immediate { return }
            lastMediaQueryKey = key

            let markerLimit = Self.maxVisibleMediaMarkers
            mediaFetchTask?.cancel()
            mediaFetchTask = Task { [weak self] in
                if !immediate {
                    try? await Task.sleep(for: .milliseconds(80))
                }
                guard !Task.isCancelled else { return }
                let points: [MapMediaPoint] = await Task.detached(priority: .userInitiated) {
                    if let sharedStore {
                        do {
                            return try sharedStore.fetchMediaMarkersInBounds(
                                minLat: bounds.minLat,
                                maxLat: bounds.maxLat,
                                minLon: bounds.minLon,
                                maxLon: bounds.maxLon,
                                filter: filter,
                                limit: markerLimit
                            ).map { row in
                                MapMediaPoint(
                                    id: row.id,
                                    path: row.path,
                                    kind: row.kind,
                                    size: row.size,
                                    capturedLocal: row.capturedLocal,
                                    latitude: row.latitude,
                                    longitude: row.longitude,
                                    isInferred: row.isInferred,
                                    placeID: row.placeID,
                                    placeName: row.placeName
                                )
                            }
                        } catch {
                            PerfLog.event("MAP_MARKERS", "GRDB query failed: \(error.localizedDescription)", warn: true)
                            return []
                        }
                    }
                    guard let storeURL else { return [] }
                    do {
                        return try RouteImportService(databaseURL: storeURL)
                            .fetchMediaMarkersInBounds(bounds: bounds, filter: filter, limit: markerLimit)
                    } catch {
                        PerfLog.event("MAP_MARKERS", "fallback query failed: \(error.localizedDescription)", warn: true)
                        return []
                    }
                }.value
                guard !Task.isCancelled, let self, let mapView = self.mapView else { return }
                guard mapView.region.span.latitudeDelta <= Self.detailZoomLatDeltaThreshold else { return }

                self.applyMediaMarkers(points)
            }
        }

        private func applyMediaMarkers(_ points: [MapMediaPoint]) {
            guard let mapView else { return }
            if points.isEmpty {
                if !mediaAnnotationsByID.isEmpty {
                    mapView.removeAnnotations(Array(mediaAnnotationsByID.values))
                    mediaAnnotationsByID.removeAll()
                }
                showingMediaMarkers = false
                syncAnnotations(placesChanged: true)
                return
            }

            showingMediaMarkers = true
            if !placeAnnotationsByID.isEmpty {
                mapView.removeAnnotations(Array(placeAnnotationsByID.values))
                placeAnnotationsByID.removeAll()
            }

            let targetIDs = Set(points.map(\.id))
            let toRemove = mediaAnnotationsByID.filter { !targetIDs.contains($0.key) }
            if !toRemove.isEmpty {
                mapView.removeAnnotations(Array(toRemove.values))
                for id in toRemove.keys { mediaAnnotationsByID.removeValue(forKey: id) }
            }

            var toAdd: [MediaMapAnnotation] = []
            for pt in points where mediaAnnotationsByID[pt.id] == nil {
                let ann = MediaMapAnnotation(point: pt, isSelectedItem: false)
                mediaAnnotationsByID[pt.id] = ann
                toAdd.append(ann)
            }
            if !toAdd.isEmpty {
                mapView.addAnnotations(toAdd)
            }
        }

        // MARK: - Overlays (Day-colored Trips, Imported Routes, Zone, Playback)

        private func syncOverlays() {
            guard let mapView else { return }
            let routeSig = makeOverlaySignature()
            let playbackSig = makePlaybackOverlaySignature()
            guard routeSig != lastOverlaySignature || playbackSig != lastPlaybackOverlaySignature else { return }
            lastOverlaySignature = routeSig
            lastPlaybackOverlaySignature = playbackSig

            let existing = mapView.overlays
            if !existing.isEmpty {
                mapView.removeOverlays(existing)
            }

            var nextOverlays: [MKOverlay] = []

            if parent.showRoute {
                let focused = parent.focusedTrip
                for trip in parent.trips where trip.id != focused?.id {
                    let dim = focused != nil
                    let segments = PostcardRouteGeometry.daySegments(for: trip)
                    for seg in segments where seg.coordinates.count > 1 {
                        var coords = seg.coordinates
                        let casing = StyledRoutePolyline(coordinates: &coords, count: coords.count)
                        casing.strokeColor = .white
                        casing.lineWidth = dim ? 3.5 : 5.5
                        casing.strokeAlpha = dim ? 0.25 : 0.85
                        nextOverlays.append(casing)

                        let line = StyledRoutePolyline(coordinates: &coords, count: coords.count)
                        line.strokeColor = PostcardTripStyle.nsColor(trip)
                        line.lineWidth = dim ? 1.8 : 3.2
                        line.strokeAlpha = dim ? 0.32 : 0.92
                        nextOverlays.append(line)
                    }
                }

                if let focused {
                    if parent.tripPlayer.isActive && parent.tripPlayer.trip?.id == focused.id {
                        let baseColor = PostcardTripStyle.nsColor(focused)
                        if parent.tripPlayer.remaining.count > 1 {
                            var rem = parent.tripPlayer.remaining
                            let casing = StyledRoutePolyline(coordinates: &rem, count: rem.count)
                            casing.strokeColor = .white
                            casing.lineWidth = 6
                            casing.strokeAlpha = 0.6
                            nextOverlays.append(casing)

                            let line = StyledRoutePolyline(coordinates: &rem, count: rem.count)
                            line.strokeColor = baseColor
                            line.lineWidth = 3
                            line.strokeAlpha = 0.4
                            nextOverlays.append(line)
                        }
                        if parent.tripPlayer.travelled.count > 1 {
                            var trav = parent.tripPlayer.travelled
                            let casing = StyledRoutePolyline(coordinates: &trav, count: trav.count)
                            casing.strokeColor = .white
                            casing.lineWidth = 10
                            casing.strokeAlpha = 0.95
                            nextOverlays.append(casing)

                            let line = StyledRoutePolyline(coordinates: &trav, count: trav.count)
                            line.strokeColor = baseColor
                            line.lineWidth = 6
                            line.strokeAlpha = 1.0
                            nextOverlays.append(line)
                        }
                    } else {
                        for seg in PostcardRouteGeometry.daySegments(for: focused) where seg.coordinates.count > 1 {
                            var coords = seg.coordinates
                            let casing = StyledRoutePolyline(coordinates: &coords, count: coords.count)
                            casing.strokeColor = PostcardPalette.nsOffWhite
                            casing.lineWidth = 7.5
                            casing.strokeAlpha = 0.95
                            nextOverlays.append(casing)

                            let line = StyledRoutePolyline(coordinates: &coords, count: coords.count)
                            line.strokeColor = PostcardTripStyle.nsColor(focused)
                            line.lineWidth = 4.5
                            line.strokeAlpha = 1.0
                            nextOverlays.append(line)
                        }
                    }
                }
            }

            // Imported GPX / Google Timeline routes
            for route in parent.importedRoutes {
                var coords = PostcardRouteGeometry.downsampledCoordinates(for: route)
                guard coords.count > 1 else { continue }
                let casing = StyledRoutePolyline(coordinates: &coords, count: coords.count)
                casing.strokeColor = PostcardPalette.nsOffWhite
                casing.lineWidth = 6
                casing.strokeAlpha = 0.8
                nextOverlays.append(casing)

                let line = StyledRoutePolyline(coordinates: &coords, count: coords.count)
                line.strokeColor = route.sourceFormat == .gpx ? PostcardPalette.nsPlum : PostcardPalette.nsSunsetOrange
                line.lineWidth = 3.5
                line.strokeAlpha = 0.95
                line.dashPattern = [7, 5]
                nextOverlays.append(line)
            }

            // Active Select Zone polygon
            if let zone = parent.activeZone {
                var corners = [
                    CLLocationCoordinate2D(latitude: zone.minLat, longitude: zone.minLon),
                    CLLocationCoordinate2D(latitude: zone.maxLat, longitude: zone.minLon),
                    CLLocationCoordinate2D(latitude: zone.maxLat, longitude: zone.maxLon),
                    CLLocationCoordinate2D(latitude: zone.minLat, longitude: zone.maxLon),
                ]
                let poly = ZoneSelectionPolygon(coordinates: &corners, count: corners.count)
                nextOverlays.append(poly)
            }

            if !nextOverlays.isEmpty {
                mapView.addOverlays(nextOverlays)
            }
        }

        private func syncStopBadgesAndPlaybackMarker() {
            guard let mapView else { return }

            let trip = parent.showRoute ? parent.focusedTrip : nil
            let sig = trip.map { "\($0.id):\($0.stops.count)" } ?? "none"
            if sig != lastStopBadgeSignature {
                lastStopBadgeSignature = sig
                if !stopBadgeAnnotations.isEmpty {
                    mapView.removeAnnotations(stopBadgeAnnotations)
                    stopBadgeAnnotations.removeAll()
                }
                if let trip {
                    let color = PostcardTripStyle.nsColor(trip)
                    var order: [Int64] = []
                    var firstStop: [Int64: TripStop] = [:]
                    var nums: [Int64: [Int]] = [:]
                    for (idx, stop) in trip.stops.enumerated() {
                        if nums[stop.placeID] == nil {
                            order.append(stop.placeID)
                            firstStop[stop.placeID] = stop
                        }
                        nums[stop.placeID, default: []].append(idx + 1)
                    }
                    let badges = order.compactMap { id -> StopBadgeAnnotation? in
                        guard let stop = firstStop[id], let list = nums[id] else { return nil }
                        let label = list.prefix(3).map(String.init).joined(separator: " · ") + (list.count > 3 ? "…" : "")
                        return StopBadgeAnnotation(
                            stopID: id,
                            labelText: label,
                            isStart: list.first == 1,
                            color: color,
                            coordinate: CLLocationCoordinate2D(latitude: stop.coordinate.latitude, longitude: stop.coordinate.longitude)
                        )
                    }
                    stopBadgeAnnotations = badges
                    if !badges.isEmpty {
                        mapView.addAnnotations(badges)
                    }
                }
            }

            // Playback moving marker
            if parent.tripPlayer.isActive,
               let coord = parent.tripPlayer.marker,
               let activeTrip = parent.tripPlayer.trip {
                let color = PostcardTripStyle.nsColor(activeTrip)
                if let existing = playbackMarkerAnnotation {
                    existing.color = color
                    existing.coordinate = coord
                } else {
                    let marker = PlaybackMarkerAnnotation(color: color, coordinate: coord)
                    playbackMarkerAnnotation = marker
                    mapView.addAnnotation(marker)
                }
            } else if let existing = playbackMarkerAnnotation {
                mapView.removeAnnotation(existing)
                playbackMarkerAnnotation = nil
            }
        }

        private func makeOverlaySignature() -> String {
            let tripSig = parent.showRoute
                ? parent.trips.map { "\($0.id)|\($0.stops.count)" }.joined(separator: ",")
                : "off"
            let focusSig = parent.focusedTrip?.id ?? "none"
            let routeSig = parent.importedRoutes.map { "\($0.id)|\($0.points.count)|\($0.tripID ?? "")" }.joined(separator: ",")
            let zoneSig = parent.activeZone.map { "\($0.minLat):\($0.maxLat):\($0.minLon):\($0.maxLon)" } ?? "none"
            return "\(tripSig)#\(focusSig)#\(routeSig)#\(zoneSig)"
        }

        private func makePlaybackOverlaySignature() -> String {
            guard parent.tripPlayer.isActive else { return "idle" }
            return "\(parent.tripPlayer.trip?.id ?? ""):\(parent.tripPlayer.travelled.count):\(parent.tripPlayer.remaining.count)"
        }

        // MARK: - MKMapViewDelegate

        public func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            if !isApplyingProgrammaticCamera && parent.tripPlayer.isActive {
                parent.tripPlayer.userInteracted()
            }
        }

        public func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            let start = ContinuousClock.now
            scheduleViewportMediaRefresh()
            PerfLog.recordIfSlow(
                "PostcardMKMapView.regionDidChange",
                since: start,
                slowMs: 16,
                detail: String(format: "latDelta=%.4f", mapView.region.span.latitudeDelta)
            )
        }

        public func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            if let cluster = annotation as? MKClusterAnnotation {
                let view = mapView.dequeueReusableAnnotationView(
                    withIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier,
                    for: cluster
                ) as? PlaceClusterAnnotationView ?? PlaceClusterAnnotationView(
                    annotation: cluster,
                    reuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier
                )
                view.configure(with: cluster)
                return view
            }

            if let placeAnn = annotation as? PlaceMapAnnotation {
                let view = mapView.dequeueReusableAnnotationView(
                    withIdentifier: PlaceMarkerAnnotationView.reuseIdentifier,
                    for: placeAnn
                ) as? PlaceMarkerAnnotationView ?? PlaceMarkerAnnotationView(
                    annotation: placeAnn,
                    reuseIdentifier: PlaceMarkerAnnotationView.reuseIdentifier
                )
                // Dots view shows every place like V1, so no clustering.
                view.clusteringIdentifier = placeAnn.markerStyle == .dots ? nil : "postcard.place"
                view.configure(with: placeAnn)
                return view
            }

            if let mediaAnn = annotation as? MediaMapAnnotation {
                let view = mapView.dequeueReusableAnnotationView(
                    withIdentifier: MediaMarkerAnnotationView.reuseIdentifier,
                    for: mediaAnn
                ) as? MediaMarkerAnnotationView ?? MediaMarkerAnnotationView(
                    annotation: mediaAnn,
                    reuseIdentifier: MediaMarkerAnnotationView.reuseIdentifier
                )
                view.clusteringIdentifier = mapView.region.span.latitudeDelta > Self.clusterMediaThreshold
                    ? "postcard.media"
                    : nil
                view.configure(with: mediaAnn)
                return view
            }

            if let stopAnn = annotation as? StopBadgeAnnotation {
                let view = mapView.dequeueReusableAnnotationView(
                    withIdentifier: StopBadgeAnnotationView.reuseIdentifier,
                    for: stopAnn
                ) as? StopBadgeAnnotationView ?? StopBadgeAnnotationView(
                    annotation: stopAnn,
                    reuseIdentifier: StopBadgeAnnotationView.reuseIdentifier
                )
                view.configure(with: stopAnn)
                return view
            }

            if let playAnn = annotation as? PlaybackMarkerAnnotation {
                let view = mapView.dequeueReusableAnnotationView(
                    withIdentifier: PlaybackMarkerAnnotationView.reuseIdentifier,
                    for: playAnn
                ) as? PlaybackMarkerAnnotationView ?? PlaybackMarkerAnnotationView(
                    annotation: playAnn,
                    reuseIdentifier: PlaybackMarkerAnnotationView.reuseIdentifier
                )
                view.configure(with: playAnn)
                return view
            }

            return nil
        }

        public func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            guard !isHandlingProgrammaticSelect else { return }
            let ann = view.annotation

            if let cluster = ann as? MKClusterAnnotation {
                let placeAnns = cluster.memberAnnotations.compactMap { $0 as? PlaceMapAnnotation }
                if !placeAnns.isEmpty {
                    let places = placeAnns.map(\.place).sorted { $0.mediaCount > $1.mediaCount }
                    parent.onSelectCluster(places)
                    return
                }
                let mediaAnns = cluster.memberAnnotations.compactMap { $0 as? MediaMapAnnotation }
                if !mediaAnns.isEmpty {
                    parent.onSelectMediaCluster(mediaAnns.map(\.point))
                    return
                }
            } else if let placeAnn = ann as? PlaceMapAnnotation {
                parent.onSelectPlace(placeAnn.place)
            } else if let mediaAnn = ann as? MediaMapAnnotation {
                parent.onSelectMediaMarker(mediaAnn.point)
            } else if let stopAnn = ann as? StopBadgeAnnotation {
                // Trip stop badges sit on top of the place pins; tapping one opens that place's panel.
                if let place = parent.places.first(where: { $0.id == stopAnn.stopID }) {
                    parent.onSelectPlace(place)
                }
                mapView.deselectAnnotation(stopAnn, animated: false)
            }
        }

        public func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
            if view.annotation is PlaceMapAnnotation && mapView.selectedAnnotations.isEmpty {
                parent.onClearSelection()
            }
        }

        public func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            if let poly = overlay as? StyledRoutePolyline {
                let renderer = MKPolylineRenderer(polyline: poly)
                renderer.strokeColor = poly.strokeColor.withAlphaComponent(poly.strokeAlpha)
                renderer.lineWidth = poly.lineWidth
                renderer.lineCap = .round
                renderer.lineJoin = .round
                renderer.lineDashPattern = poly.dashPattern
                return renderer
            }
            if let zone = overlay as? ZoneSelectionPolygon {
                let renderer = MKPolygonRenderer(polygon: zone)
                renderer.strokeColor = PostcardPalette.nsSunsetOrange
                renderer.fillColor = PostcardPalette.nsSunsetOrange.withAlphaComponent(0.12)
                renderer.lineWidth = 2.0
                renderer.lineDashPattern = [6, 4]
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

// MARK: - Recycled MKAnnotationView Subclasses

private final class PlaceMarkerAnnotationView: MKAnnotationView {
    static let reuseIdentifier = "PostcardPlaceMarker"

    private let container = NSView()
    private let imageView = NSImageView()
    private let dotView = NSView()
    private let countLabel = NSTextField(labelWithString: "")
    private let inferredRing = CAShapeLayer()
    private let inferredBadge = NSView()
    private var currentCoverPath: String?
    private var loadTask: Task<Void, Never>?

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        currentCoverPath = nil
        imageView.image = nil
        inferredRing.isHidden = true
        inferredBadge.isHidden = true
    }

    private func setupViews() {
        frame = NSRect(x: 0, y: 0, width: 46, height: 46)
        wantsLayer = true

        container.wantsLayer = true
        container.frame = bounds
        addSubview(container)

        dotView.wantsLayer = true
        dotView.frame = NSRect(x: 8, y: 8, width: 30, height: 30)
        dotView.layer?.cornerRadius = 15
        dotView.layer?.borderWidth = 2
        dotView.layer?.borderColor = PostcardPalette.nsOffWhite.cgColor
        container.addSubview(dotView)

        imageView.wantsLayer = true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.frame = NSRect(x: 4, y: 4, width: 38, height: 38)
        imageView.layer?.cornerRadius = 19
        imageView.layer?.masksToBounds = true
        imageView.layer?.borderWidth = 2.5
        container.addSubview(imageView)

        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        countLabel.textColor = PostcardPalette.nsOffWhite
        countLabel.alignment = .center
        countLabel.frame = NSRect(x: 0, y: 15, width: 46, height: 15)
        container.addSubview(countLabel)

        inferredRing.fillColor = nil
        inferredRing.strokeColor = PostcardPalette.nsSunsetOrange.cgColor
        inferredRing.lineWidth = 2.2
        inferredRing.lineDashPattern = [4, 3]
        inferredRing.isHidden = true
        container.layer?.addSublayer(inferredRing)

        inferredBadge.wantsLayer = true
        inferredBadge.frame = NSRect(x: 30, y: 30, width: 16, height: 16)
        inferredBadge.layer?.cornerRadius = 8
        inferredBadge.layer?.backgroundColor = PostcardPalette.nsSunsetOrange.cgColor
        inferredBadge.layer?.borderColor = PostcardPalette.nsNight.cgColor
        inferredBadge.layer?.borderWidth = 0.75
        let q = NSTextField(labelWithString: "?")
        q.font = NSFont.systemFont(ofSize: 10, weight: .heavy)
        q.textColor = PostcardPalette.nsNight
        q.alignment = .center
        q.frame = NSRect(x: 0, y: 1, width: 16, height: 14)
        inferredBadge.addSubview(q)
        inferredBadge.isHidden = true
        container.addSubview(inferredBadge)
    }

    func configure(with ann: PlaceMapAnnotation) {
        loadTask?.cancel()
        loadTask = nil

        alphaValue = ann.isFocused ? 1.0 : 0.42
        let count = ann.gpsBreakdown.totalCount > 0 ? ann.gpsBreakdown.totalCount : ann.place.mediaCount
        let isInferred = ann.gpsBreakdown.isAllInferred

        if ann.markerStyle == .dots {
            // V1-style dot: small circle, area scales with media count, no label.
            currentCoverPath = nil
            imageView.isHidden = true
            countLabel.isHidden = true
            inferredRing.isHidden = true
            inferredBadge.isHidden = true
            dotView.isHidden = false
            let t = sqrt(Double(max(count, 1)) / Double(max(ann.maxCount, 1)))
            let size = CGFloat(8 + 18 * t) * (ann.isSelectedPlace ? 1.3 : 1)
            let origin = (46 - size) / 2
            dotView.frame = NSRect(x: origin, y: origin, width: size, height: size)
            dotView.layer?.cornerRadius = size / 2
            dotView.layer?.backgroundColor = (ann.isSelectedPlace ? NSColor.systemRed : NSColor.systemBlue)
                .withAlphaComponent(0.65).cgColor
            dotView.layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
            dotView.layer?.borderWidth = ann.isSelectedPlace ? 2 : 1
            displayPriority = .required
        } else if let cover = ann.coverPath, ann.markerStyle == .pins {
            dotView.isHidden = true
            countLabel.isHidden = true
            imageView.isHidden = false
            imageView.layer?.borderColor = (ann.isSelectedPlace ? PostcardPalette.nsClay : PostcardPalette.nsOffWhite).cgColor
            imageView.layer?.borderWidth = ann.isSelectedPlace ? 3.0 : 2.2

            let ringPath = CGPath(ellipseIn: NSRect(x: 2, y: 2, width: 42, height: 42), transform: nil)
            inferredRing.path = ringPath
            inferredRing.isHidden = true  // inferred ring and ? badge removed from map markers
            inferredBadge.isHidden = true

            if currentCoverPath != cover || imageView.image == nil {
                currentCoverPath = cover
                if let cached = CoverImageCache.shared.cachedImage(for: cover, pixels: 96) {
                    imageView.image = cached
                } else {
                    imageView.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
                    loadTask = Task { [weak self] in
                        let img = await CoverImageCache.shared.image(for: cover, pixels: 96)
                        guard !Task.isCancelled, let self, self.currentCoverPath == cover, let img else { return }
                        self.imageView.image = img
                    }
                }
            }
            displayPriority = .defaultHigh
        } else {
            currentCoverPath = nil
            imageView.isHidden = true
            dotView.isHidden = false
            countLabel.isHidden = false

            let ratio = sqrt(Double(max(count, 1)) / Double(max(ann.maxCount, 1)))
            let size = CGFloat(22 + 16 * ratio)
            let origin = (46 - size) / 2
            dotView.frame = NSRect(x: origin, y: origin, width: size, height: size)
            dotView.layer?.cornerRadius = size / 2
            let fill = ann.isSelectedPlace
                ? PostcardPalette.nsClay
                : (isInferred ? PostcardPalette.nsSunsetOrange : PostcardPalette.nsNight)
            dotView.layer?.backgroundColor = fill.cgColor
            dotView.layer?.borderColor = (ann.isSelectedPlace ? PostcardPalette.nsOffWhite : PostcardPalette.nsCream).cgColor
            dotView.layer?.borderWidth = ann.isSelectedPlace ? 2.5 : 1.75

            countLabel.stringValue = count > 999 ? "999+" : "\(count)"
            countLabel.textColor = isInferred && !ann.isSelectedPlace ? PostcardPalette.nsNight : PostcardPalette.nsOffWhite
            countLabel.frame = NSRect(x: 0, y: (46 - 14) / 2, width: 46, height: 14)

            let ringInset = origin - 2.5
            inferredRing.path = CGPath(ellipseIn: NSRect(x: ringInset, y: ringInset, width: size + 5, height: size + 5), transform: nil)
            inferredRing.isHidden = true
            inferredBadge.isHidden = true
            displayPriority = .defaultLow
        }
    }
}

private final class MediaMarkerAnnotationView: MKAnnotationView {
    static let reuseIdentifier = "PostcardMediaMarker"

    private let imageView = NSImageView()
    private let inferredRing = CAShapeLayer()
    private let inferredBadge = NSView()
    private let videoIcon = NSImageView()
    private var currentMediaID: Int64?
    private var loadTask: Task<Void, Never>?

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        currentMediaID = nil
        imageView.image = nil
        inferredRing.isHidden = true
        inferredBadge.isHidden = true
        videoIcon.isHidden = true
    }

    private func setupViews() {
        frame = NSRect(x: 0, y: 0, width: 42, height: 42)
        wantsLayer = true

        imageView.wantsLayer = true
        imageView.frame = NSRect(x: 3, y: 3, width: 36, height: 36)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.layer?.cornerRadius = 8
        imageView.layer?.masksToBounds = true
        imageView.layer?.backgroundColor = PostcardTheme.nsSecondarySurface.cgColor
        imageView.layer?.borderColor = PostcardPalette.nsOffWhite.cgColor
        imageView.layer?.borderWidth = 2
        addSubview(imageView)

        inferredRing.fillColor = nil
        inferredRing.strokeColor = PostcardPalette.nsSunsetOrange.cgColor
        inferredRing.lineWidth = 2.0
        inferredRing.lineDashPattern = [4, 3]
        inferredRing.path = CGPath(roundedRect: NSRect(x: 1, y: 1, width: 40, height: 40), cornerWidth: 9, cornerHeight: 9, transform: nil)
        inferredRing.isHidden = true
        layer?.addSublayer(inferredRing)

        inferredBadge.wantsLayer = true
        inferredBadge.frame = NSRect(x: 26, y: 26, width: 15, height: 15)
        inferredBadge.layer?.cornerRadius = 7.5
        inferredBadge.layer?.backgroundColor = PostcardPalette.nsSunsetOrange.cgColor
        inferredBadge.layer?.borderColor = PostcardPalette.nsNight.cgColor
        inferredBadge.layer?.borderWidth = 0.75
        let q = NSTextField(labelWithString: "?")
        q.font = NSFont.systemFont(ofSize: 9, weight: .heavy)
        q.textColor = PostcardPalette.nsNight
        q.alignment = .center
        q.frame = NSRect(x: 0, y: 1, width: 15, height: 13)
        inferredBadge.addSubview(q)
        inferredBadge.isHidden = true
        addSubview(inferredBadge)

        videoIcon.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: "Video")
        videoIcon.contentTintColor = .white
        videoIcon.frame = NSRect(x: 6, y: 6, width: 13, height: 13)
        videoIcon.isHidden = true
        addSubview(videoIcon)
    }

    func configure(with ann: MediaMapAnnotation) {
        loadTask?.cancel()
        loadTask = nil

        let pt = ann.point
        currentMediaID = pt.id
        inferredRing.isHidden = !pt.isInferred
        inferredBadge.isHidden = !pt.isInferred
        videoIcon.isHidden = pt.kind != .video

        if let cached = ThumbnailLoader.shared.cachedImage(path: pt.path, size: pt.size, pixels: 128) {
            imageView.image = cached
        } else {
            imageView.image = NSImage(systemSymbolName: pt.kind == .video ? "film" : "photo", accessibilityDescription: nil)
            let targetID = pt.id
            let path = pt.path
            let size = pt.size
            loadTask = Task { [weak self] in
                let loaded = await ThumbnailLoader.shared.thumbnail(path: path, size: size, pixels: 128)
                guard !Task.isCancelled, let self, self.currentMediaID == targetID, let img = loaded?.image else { return }
                self.imageView.image = img
            }
        }
    }
}

private final class PlaceClusterAnnotationView: MKAnnotationView {
    private let bubble = NSView()
    private let label = NSTextField(labelWithString: "")
    private let inferredRing = CAShapeLayer()
    private let inferredDot = NSView()

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        frame = NSRect(x: 0, y: 0, width: 46, height: 46)
        wantsLayer = true

        bubble.wantsLayer = true
        bubble.frame = NSRect(x: 4, y: 4, width: 38, height: 38)
        bubble.layer?.cornerRadius = 19
        bubble.layer?.backgroundColor = PostcardPalette.nsNight.cgColor
        bubble.layer?.borderColor = PostcardPalette.nsOffWhite.cgColor
        bubble.layer?.borderWidth = 2.2
        addSubview(bubble)

        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        label.textColor = PostcardPalette.nsOffWhite
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 12, width: 38, height: 14)
        bubble.addSubview(label)

        inferredRing.fillColor = nil
        inferredRing.strokeColor = PostcardPalette.nsSunsetOrange.cgColor
        inferredRing.lineWidth = 2
        inferredRing.lineDashPattern = [4, 3]
        inferredRing.path = CGPath(ellipseIn: NSRect(x: 2, y: 2, width: 42, height: 42), transform: nil)
        inferredRing.isHidden = true
        layer?.addSublayer(inferredRing)

        inferredDot.wantsLayer = true
        inferredDot.frame = NSRect(x: 31, y: 31, width: 14, height: 14)
        inferredDot.layer?.cornerRadius = 7
        inferredDot.layer?.backgroundColor = PostcardPalette.nsSunsetOrange.cgColor
        let q = NSTextField(labelWithString: "?")
        q.font = NSFont.systemFont(ofSize: 9, weight: .heavy)
        q.textColor = PostcardPalette.nsNight
        q.alignment = .center
        q.frame = NSRect(x: 0, y: 0.5, width: 14, height: 13)
        inferredDot.addSubview(q)
        inferredDot.isHidden = true
        addSubview(inferredDot)
    }

    func configure(with cluster: MKClusterAnnotation) {
        let placeMembers = cluster.memberAnnotations.compactMap { $0 as? PlaceMapAnnotation }
        let mediaMembers = cluster.memberAnnotations.compactMap { $0 as? MediaMapAnnotation }

        let total: Int
        if !placeMembers.isEmpty {
            total = placeMembers.reduce(0) { $0 + ($1.gpsBreakdown.totalCount > 0 ? $1.gpsBreakdown.totalCount : $1.place.mediaCount) }
        } else {
            total = max(mediaMembers.count, cluster.memberAnnotations.count)
        }

        label.stringValue = total >= 1000 ? "\(total / 1000)k" : "\(total)"
        inferredRing.isHidden = true
        inferredDot.isHidden = true
        displayPriority = .required
    }
}

private final class StopBadgeAnnotationView: MKAnnotationView {
    static let reuseIdentifier = "PostcardStopBadge"

    private let pill = NSView()
    private let label = NSTextField(labelWithString: "")

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        frame = NSRect(x: 0, y: 0, width: 56, height: 20)
        // Sit above the 46-pt photo marker, and take no part in collisions: overlapping
        // badges made MapKit hide the place photos underneath while a trip was shown.
        centerOffset = NSPoint(x: 0, y: -36)
        collisionMode = .none

        pill.wantsLayer = true
        pill.layer?.cornerRadius = 9
        pill.layer?.borderColor = PostcardPalette.nsOffWhite.cgColor
        pill.layer?.borderWidth = 1.5
        addSubview(pill)

        label.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        pill.addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with ann: StopBadgeAnnotation) {
        let text = ann.isStart ? "⚑ \(ann.labelText)" : ann.labelText
        label.stringValue = text
        label.sizeToFit()
        let width = max(22, min(label.frame.width + 12, 72))
        frame = NSRect(x: 0, y: 0, width: width, height: 18)
        pill.frame = bounds
        pill.layer?.backgroundColor = ann.color.cgColor
        label.frame = NSRect(x: 4, y: 2, width: width - 8, height: 14)
        displayPriority = .defaultHigh
    }
}

private final class PlaybackMarkerAnnotationView: MKAnnotationView {
    static let reuseIdentifier = "PostcardPlaybackMarker"

    private let pulseLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()

    override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        canShowCallout = false
        frame = NSRect(x: 0, y: 0, width: 32, height: 32)
        wantsLayer = true

        pulseLayer.frame = bounds
        pulseLayer.path = CGPath(ellipseIn: NSRect(x: 2, y: 2, width: 28, height: 28), transform: nil)
        layer?.addSublayer(pulseLayer)

        dotLayer.frame = bounds
        dotLayer.path = CGPath(ellipseIn: NSRect(x: 8, y: 8, width: 16, height: 16), transform: nil)
        dotLayer.strokeColor = NSColor.white.cgColor
        dotLayer.lineWidth = 3
        layer?.addSublayer(dotLayer)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with ann: PlaybackMarkerAnnotation) {
        pulseLayer.fillColor = ann.color.withAlphaComponent(0.35).cgColor
        dotLayer.fillColor = ann.color.cgColor
        displayPriority = .required
    }
}
