// Trip playback: flies the map from stop to stop in visit order and shows a few photos of each
// stop. The player owns all playback state (MapScreen holds it in @State); the map itself is
// moved through the `CameraDriver` closures MapScreen installs, so no camera state lives here.
//
// State machine (`phase`):
//   idle ─start─► overview ─► flying ─► dwelling ─► flying … ─► finished ─replay─► overview
// Pausing keeps the phase and sets `isPaused`; resuming restarts the driver task from the
// current stop (re-flying if the stop was not reached yet, continuing the dwell otherwise).

import AppCore
import AppKit
import MapKit
import QuickLookThumbnailing
import SwiftUI
import TLEModels

/// Lets other views (the Trips panel lives in the inspector, outside MapScreen's environment)
/// ask the map to play a trip. MapScreen observes `pending`, starts playback and clears it.
@MainActor @Observable
final class PlaybackRequests {
    static let shared = PlaybackRequests()
    var pending: String?
    private init() {}

    func play(_ trip: Trip) { pending = trip.id }
}

/// One stop of the playback: consecutive visits and stops closer than 1 km are merged.
struct PlaybackStop: Identifiable, Sendable {
    let id: Int
    /// Index of the first merged stop in `Trip.stops` (used to place the marker on the route).
    var tripIndex: Int
    var placeIDs: [Int64]
    var coordinate: Coordinate
    var arrived: String
    var left: String
}

struct StopThumb: Identifiable, Hashable {
    let media: MediaSummary
    var id: String { media.path }
    var url: URL { URL(fileURLWithPath: media.path) }
    var isVideo: Bool { media.kind == .video }
}

@MainActor @Observable
final class TripPlayer {
    enum Phase { case idle, overview, flying, dwelling, finished }

    /// Camera operations provided by MapScreen.
    struct CameraDriver {
        var fit: @MainActor ([Coordinate], Double) -> Void
        var fly: @MainActor (MapCamera, Double) -> Void
    }

    // MARK: Observable state

    var camera: CameraDriver?
    private(set) var trip: Trip?
    private(set) var stops: [PlaybackStop] = []
    private(set) var index = 0
    private(set) var phase: Phase = .idle
    private(set) var isPaused = false
    var speed: Double = 1
    private(set) var dwellFraction = 0.0
    private(set) var travelled: [CLLocationCoordinate2D] = []
    private(set) var remaining: [CLLocationCoordinate2D] = []
    private(set) var marker: CLLocationCoordinate2D?
    private(set) var thumbs: [StopThumb] = []
    var previewURL: URL?

    var isActive: Bool { phase != .idle }
    var currentStop: PlaybackStop? { phase == .idle || phase == .overview ? nil : stops[safe: index] }
    var overallProgress: Double {
        guard !stops.isEmpty else { return 0 }
        if phase == .finished { return 1 }
        let within = phase == .dwelling ? dwellFraction : 0
        return min((Double(index) + within) / Double(stops.count), 1)
    }

    // MARK: Private state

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
    @ObservationIgnored private var imageCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 400
        return c
    }()

    private static let dwellSeconds = 2.5
    private static let settleDistance = 5_000.0

    // MARK: Commands

    func start(_ trip: Trip, model: AppModel) {
        PerfLog.event("PLAYER", "start trip=\(trip.id) rawStops=\(trip.stops.count)")
        cancelTasks()
        let stops = Self.compress(trip)
        guard !stops.isEmpty else { return }
        PerfLog.event("PLAYER", "compressed stops=\(stops.count)")
        self.trip = trip
        self.model = model
        self.stops = stops
        placeNames = model.places.reduce(into: [:]) { result, place in
            if let name = place.name, !name.isEmpty { result[place.id] = name }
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

    func replay() {
        guard let trip, let model else { return }
        start(trip, model: model)
    }

    func pause() {
        guard isActive, phase != .finished, !isPaused else { return }
        driver?.cancel()
        driver = nil
        isPaused = true
    }

    func resume() {
        guard isActive, phase != .finished, isPaused else { return }
        isPaused = false
        launch(from: index, overview: false, fly: !arrived, autoAdvance: true)
    }

    func togglePlayPause() {
        if phase == .finished { replay() } else if isPaused { resume() } else { pause() }
    }

    var canGoBack: Bool { isActive && (phase == .finished || index > 0) }
    var canGoForward: Bool { isActive && phase != .finished && index < stops.count - 1 }

    func previous() {
        guard canGoBack else { return }
        go(to: phase == .finished ? stops.count - 1 : index - 1)
    }

    func next() {
        guard canGoForward else { return }
        go(to: index + 1)
    }

    /// Exits playback; the map goes back to showing the whole trip.
    func stop(restoreCamera: Bool = true) {
        PerfLog.event("PLAYER", "stop restoreCamera=\(restoreCamera) phase=\(phase) index=\(index) thumbs=\(thumbs.count)")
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
        if restoreCamera, !coordinates.isEmpty { camera?.fit(coordinates, 0.8) }
    }

    /// The user moved the map by hand: stop flying so we don't fight them.
    func userInteracted() {
        guard isActive, phase != .finished, !isPaused, previewURL == nil else { return }
        pause()
    }

    func preview(_ thumb: StopThumb) {
        pause()
        previewURL = thumb.url
    }

    /// Space / arrows / Esc. Returns true when the key was used.
    func handleKey(_ keyCode: UInt16) -> Bool {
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

    // MARK: Text

    /// The place note ("best dosa here") of a stop, if any of its places has one.
    func note(for stop: PlaybackStop) -> String? {
        guard let model else { return nil }
        return stop.placeIDs.lazy.compactMap { model.annotation(for: $0)?.note }.first { !$0.isEmpty }
    }

    func title(for stop: PlaybackStop) -> String {
        for id in stop.placeIDs { if let name = placeNames[id] { return name } }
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
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    func arrivalText(_ stop: PlaybackStop) -> String {
        guard let t = LocalDateTime(isoString: stop.arrived) else { return stop.arrived }
        let parts = DateComponents(year: t.year, month: t.month, day: t.day, hour: t.hour, minute: t.minute)
        guard let date = Self.utcCalendar.date(from: parts) else { return stop.arrived }
        return Self.dateFormatter.string(from: date)
    }

    // MARK: Driver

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
            camera?.fit(trip.coordinates, 1.5)
            try await pause(seconds: 2.0)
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
        withAnimation(.easeOut(duration: 0.3)) { thumbs = [] }
        phase = .finished
        isPaused = false
        setProgress(Double(trip.stops.count - 1))
        marker = nil
        camera?.fit(trip.coordinates, 1.5)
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

    // MARK: Camera choreography

    private func flight(to i: Int) async throws {
        PerfLog.event("PLAYER", "flight stop=\(i)/\(stops.count) places=\(stops[i].placeIDs)")
        phase = .flying
        arrived = false
        dwellFraction = 0
        thumbTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { thumbs = [] }
        warm(stop: stops[i])

        let stop = stops[i]
        let from = stops[safe: i - 1]
        let distanceKm = from.map { Self.distanceKm($0.coordinate, stop.coordinate) } ?? 0
        let base = i == 0 ? 1.5 : min(3, max(1, 0.8 + distanceKm / 400))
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
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        defer { ticker.cancel() }

        let settle = Self.camera(at: stop.coordinate, distance: Self.settleDistance)
        if let from, distanceKm > 15 {
            // Pull out so both stops are in view, then descend on the destination.
            let mid = Coordinate(latitude: (from.coordinate.latitude + stop.coordinate.latitude) / 2,
                                 longitude: Self.midLongitude(from.coordinate.longitude, stop.coordinate.longitude))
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

    /// Camera centred slightly south of `coordinate`, so the stop sits above the bottom card.
    private static func camera(at coordinate: Coordinate, distance: Double) -> MapCamera {
        let shift = distance * 0.09 / 111_320
        let lat = min(max(coordinate.latitude - shift, -80), 80)
        return MapCamera(centerCoordinate: CLLocationCoordinate2D(latitude: lat, longitude: coordinate.longitude),
                         distance: distance, heading: 0, pitch: 0)
    }

    private static func midLongitude(_ a: Double, _ b: Double) -> Double {
        var d = b - a
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        var m = a + d / 2
        if m > 180 { m -= 360 } else if m < -180 { m += 360 }
        return m
    }

    // MARK: Route progress

    private func buildPath(_ trip: Trip) {
        var points: [CLLocationCoordinate2D] = []
        var offsets = [0]
        for (a, b) in zip(trip.stops, trip.stops.dropFirst()) {
            let segment = RouteGeometry.arc(a.coordinate, b.coordinate)
            points.append(contentsOf: points.isEmpty ? segment : Array(segment.dropFirst()))
            offsets.append(max(points.count - 1, 0))
        }
        path = points
        segmentOffsets = offsets
    }

    /// `p` is a fractional index into `Trip.stops`.
    private func setProgress(_ p: Double) {
        guard let trip else { return }
        progress = p
        guard path.count > 1, segmentOffsets.count >= 2 else {
            marker = stops.first.map { CLLocationCoordinate2D(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
            return
        }
        let clamped = min(max(p, 0), Double(trip.stops.count - 1))
        let k = min(Int(clamped), segmentOffsets.count - 2)
        let f = clamped - Double(k)
        let position = Double(segmentOffsets[k]) + f * Double(segmentOffsets[k + 1] - segmentOffsets[k])
        let lo = min(Int(position), path.count - 1)
        let hi = min(lo + 1, path.count - 1)
        let u = position - Double(lo)
        let a = path[lo], b = path[hi]
        let point = CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * u,
                                           longitude: a.longitude + (b.longitude - a.longitude) * u)
        marker = point
        travelled = Array(path[0...lo]) + [point]
        remaining = [point] + Array(path[hi...])
    }

    // MARK: Stops

    nonisolated static func compress(_ trip: Trip) -> [PlaybackStop] {
        var result: [PlaybackStop] = []
        for (k, stop) in trip.stops.enumerated() {
            if var last = result.last,
               last.placeIDs.contains(stop.placeID) || distanceKm(last.coordinate, stop.coordinate) < 1 {
                last.left = stop.left
                if !last.placeIDs.contains(stop.placeID) { last.placeIDs.append(stop.placeID) }
                result[result.count - 1] = last
            } else {
                result.append(PlaybackStop(id: result.count, tripIndex: k, placeIDs: [stop.placeID],
                                           coordinate: stop.coordinate, arrived: stop.arrived, left: stop.left))
            }
        }
        return result
    }

    nonisolated static func distanceKm(_ a: Coordinate, _ b: Coordinate) -> Double {
        let r = 6371.0, rad = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * rad, dLon = (b.longitude - a.longitude) * rad
        let h = sin(dLat / 2) * sin(dLat / 2)
            + cos(a.latitude * rad) * cos(b.latitude * rad) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, h.squareRoot()))
    }

    // MARK: Photos

    private func media(inPlace id: Int64) async -> [MediaSummary] {
        if let cached = mediaCache[id] { return cached }
        let loaded = await model?.loadMedia(inPlace: id) ?? []
        mediaCache[id] = loaded
        return loaded
    }

    /// All viewable photos and videos taken during the stop (chronological), else any from its places.
    private func pick(for stop: PlaybackStop) async -> [MediaSummary] {
        if let cached = pickedCache[stop.id] { return cached }
        let start = ContinuousClock.now
        var all: [MediaSummary] = []
        for id in stop.placeIDs { all += await media(inPlace: id) }
        let from = String(stop.arrived.prefix(19)), to = String(stop.left.prefix(19))
        let inWindow = all.filter { item in
            guard let c = item.capturedAt else { return false }
            let t = c.prefix(19)
            return t >= from && t <= to
        }
        let pool = inWindow.isEmpty ? all : inWindow
        let ordered = pool
            .filter { item in
                let lower = item.path.lowercased()
                return !lower.hasSuffix(".insv") && !lower.hasSuffix(".insp")
            }
            .sorted { ($0.capturedAt ?? "") < ($1.capturedAt ?? "") }
        let available = await Task.detached(priority: .userInitiated) {
            ordered.filter { FileManager.default.fileExists(atPath: $0.path) }
        }.value
        pickedCache[stop.id] = available
        PerfLog.recordIfSlow("TripPlayer.pick", since: start, slowMs: 0,
                             detail: "stop=\(stop.id) all=\(all.count) pool=\(pool.count) avail=\(available.count)")
        return available
    }

    func thumbnail(for item: MediaSummary) async -> NSImage? {
        let key = item.path as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        let start = ContinuousClock.now
        let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: item.path),
                                                   size: CGSize(width: 160, height: 160),
                                                   scale: 2, representationTypes: .thumbnail)
        guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else {
            PerfLog.recordIfSlow("TripPlayer.thumbFail", since: start, slowMs: 50, detail: item.path)
            return nil
        }
        let cg = representation.cgImage
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        imageCache.setObject(image, forKey: key)
        PerfLog.recordIfSlow("TripPlayer.thumbnail", since: start, slowMs: 80, detail: (item.path as NSString).lastPathComponent)
        return image
    }

    /// Starts preparing the destination's first visible photos while the camera is still flying.
    private func warm(stop: PlaybackStop) {
        warmTask?.cancel()
        warmTask = Task { [weak self] in
            guard let self else { return }
            for item in (await pick(for: stop)).prefix(12) {
                if Task.isCancelled { return }
                _ = await thumbnail(for: item)
            }
        }
    }

    private func loadThumbs(for stop: PlaybackStop) {
        thumbTask?.cancel()
        thumbTask = Task { [weak self] in
            guard let self else { return }
            let items = await pick(for: stop)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                thumbs = items.map(StopThumb.init)
            }
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
