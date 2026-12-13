// The app's single source of truth. Feature targets read its state and call its actions;
// they keep purely visual state (hover, zoom, thumbnail caches) to themselves.

import AppKit
import Foundation
import Observation
import TLELibrary
import TLEModels
import TLEStore
import TLEVision

/// State of the current (or last) scan, for the toolbar and progress UI.
public struct ScanState: Sendable {
    public var isRunning: Bool
    public var progress: ScanProgress
    public var summary: ScanSummary?
    public var wasCancelled: Bool
    public var error: String?
}

/// State of background place naming (reverse geocoding).
public struct NamingState: Sendable, Hashable {
    public var isRunning: Bool
    public var named: Int
    public var total: Int
}

@MainActor
@Observable
public final class AppModel {
    // MARK: Library handles
    public private(set) var store: LibraryStore?
    public private(set) var queries: LibraryQueries?
    public private(set) var service: LibraryService?

    // MARK: Data (reloaded from the database by `reload()`)
    public private(set) var folders: [FolderStatus] = []
    /// All places in route order (first capture ascending).
    public private(set) var places: [PlaceSummary] = []
    public private(set) var availableYears: [Int] = []
    public private(set) var libraryStatus: LibraryStatus?
    /// Located media in capture order (place + time), the raw material for trips.
    public private(set) var timeline: [TimelinePoint] = [] {
        didSet { timedTimeline = TimedPoint.parse(timeline) }
    }
    /// `timeline` with capture times parsed once, for fast trip building.
    private var timedTimeline: [TimedPoint] = []

    // MARK: UI state shared across features
    public var filter = PlaceFilter() {
        didSet {
            guard filter != oldValue else { return }
            persist(filter, key: PlaceFilter.settingsKey)
            refreshFilteredPlaces()
            rebuildTrips(dataChanged: false)
        }
    }
    public var settings = AppSettings() {
        didSet {
            persist(settings, key: AppSettings.settingsKey)
            if settings.visualSearchEnabled != oldValue.visualSearchEnabled, store != nil {
                visualSearchSettingChanged(enabled: settings.visualSearchEnabled)
            }
        }
    }
    /// Lets AI agents rename places through `tle mcp --allow-writes`. Stored on its own key so the
    /// MCP server (which can't decode AppSettings) reads it on every call.
    public var mcpAllowWrites = false { didSet { persist(mcpAllowWrites, key: MCPSettings.allowWritesKey) } }
    public var selectedPlaceID: Int64? {
        didSet {
            guard selectedPlaceID != oldValue else { return }
            let prevTrip = selectedTripID
            // Clicking a place highlights the trip it belongs to: if the trip picked in the
            // Trips panel doesn't contain this place, switch to the place's own trip.
            if let place = selectedPlaceID {
                let kept = selectedTripID.flatMap { id in trips.first(where: { $0.id == id }) }?.placeIDs.contains(place) == true
                if !kept {
                    selectedTripID = trips.last { $0.placeIDs.contains(place) }?.id
                }
            }
            PerfLog.event("MODEL", "selectedPlaceID \(oldValue.map(String.init) ?? "nil") -> \(selectedPlaceID.map(String.init) ?? "nil") trip \(prevTrip ?? "nil") -> \(selectedTripID ?? "nil")")
        }
    }
    /// Trip chosen in the Trips panel (nil = all trips).
    public var selectedTripID: String?
    /// Whether the Trips panel is open in the right-hand inspector.
    public var showTripsPanel = false

    /// The inspector is open when a place is selected or the Trips panel is open.
    public var isInspectorPresented: Bool { selectedPlaceID != nil || showTripsPanel }

    /// Closes the inspector completely (place gallery and Trips panel).
    public func closeInspector() {
        selectedPlaceID = nil
        showTripsPanel = false
    }

    /// Set when the map should zoom to a whole trip (picked in the Trips panel); the map
    /// clears it after zooming. Highlighting a trip by clicking a place doesn't set this.
    public var tripZoomRequest: String?

    /// Focuses a trip (nil = all trips), makes sure routes are visible and zooms to it.
    public func focusTrip(_ trip: Trip?) {
        PerfLog.event("MODEL", "focusTrip \(trip?.id ?? "nil") stops=\(trip?.stops.count ?? 0)")
        selectedTripID = trip?.id
        if let trip {
            settings.showRoute = true
            tripZoomRequest = trip.id
        }
    }
    public var showStats = false
    /// Shows the year recap poster sheet (RecapFeature).
    public var showRecapPoster = false
    /// About sheet (who built the app) and the privacy & safety FAQ.
    public var showAbout = false
    public var showFAQ = false
    /// Shows the global search panel (⌘F).
    public var showSearch = false
    /// Folder → places index for search, built on demand (`loadFolderIndex`).
    public private(set) var folderIndex: [FolderIndexEntry] = []
    private var folderIndexIsStale = true
    /// Ask the map to zoom to these coordinates (cleared by the map after zooming).
    public var mapZoomRequest: [Coordinate]?
    public private(set) var scanState: ScanState?
    public private(set) var namingState: NamingState?
    /// Last user-facing error or notice (shown as an alert by the app shell).
    public var alertMessage: String?

    // MARK: Natural-language search (see VisualSearch.swift)
    /// Background indexing progress; nil when idle.
    public internal(set) var visualIndexState: VisualIndexState?
    public internal(set) var visualSearchStatus: VisualSearchStatus = .off
    /// Folder path → search-index progress (sidebar).
    public internal(set) var folderIndexCounts: [String: FolderIndexCount] = [:]
    /// The moment player sheet (a search result being played).
    public var momentPlayback: MomentPlayback?
    @ObservationIgnored var visualIndexTask: Task<Void, Never>?
    @ObservationIgnored var clipModel: ClipModel?
    @ObservationIgnored var clipModelTask: Task<ClipModel?, Never>?
    @ObservationIgnored var visualSearch: VisualSearchService?
    @ObservationIgnored var mountObserver: NSObjectProtocol?

    private var scanHandle: ScanHandle?
    private var scanTask: Task<Void, Never>?
    private var namingTask: Task<Void, Never>?

    public init() {}

    // MARK: Derived

    /// Places passing the year/month filter. Stored, and only reassigned when it changes: the map
    /// re-diffs every marker whenever it gets a new array, even an equal one.
    public private(set) var filteredPlaces: [PlaceSummary] = []

    private func refreshFilteredPlaces() {
        let filter = self.filter
        let new = places.filter { filter.matches(month: $0.month) }
        if new != filteredPlaces { filteredPlaces = new }
    }

    public var selectedPlace: PlaceSummary? {
        guard let id = selectedPlaceID else { return nil }
        return places.first { $0.id == id }
    }

    public var isScanning: Bool { scanState?.isRunning == true }

    /// Trips within the current filter, in date order (see `TripBuilder`). Cached: rebuilt on
    /// reload and when the filter changes, not on every view update.
    public private(set) var trips: [Trip] = []
    /// Saved trip names, notes and covers (persisted in the library's settings table).
    private var tripNames: [TripName] = []
    /// Saved place notes and covers, and their match to current place ids.
    private var savedPlaceAnnotations: [PlaceAnnotation] = []
    private var placeAnnotationIndex: [Int64: Int] = [:]
    public private(set) var placeAnnotations: [Int64: PlaceAnnotation] = [:]

    /// Trips for one calendar year, with saved names applied, independent of the sidebar filter
    /// (used by the year recap poster).
    public func trips(forYear year: Int) -> [Trip] {
        let prefix = String(format: "%04d-", year)
        return assembleTrips { $0.month.hasPrefix(prefix) }
    }

    /// Detected trips (with saved names) merged with the trips the user created.
    private func assembleTrips(include: (PlaceSummary) -> Bool = { _ in true }) -> [Trip] {
        var detected = TripBuilder.build(timeline: timedTimeline, places: places, include: include)
        TripNameMatcher.apply(tripNames, to: &detected)
        let manual = TripBuilder.manual(tripNames, timeline: timedTimeline, places: places, include: include)
        return TripBuilder.merge(detected: detected, manual: manual)
    }

    /// All trips (ignoring the year/month filter) with saved names applied. Cached: rebuilt
    /// with `trips`, so views can call this freely.
    public func allTrips() -> [Trip] { cachedAllTrips }
    private var cachedAllTrips: [Trip] = []

    // MARK: Search

    /// Builds the folder index used by search (once per library change).
    public func loadFolderIndex() async {
        guard folderIndexIsStale, let queries else { return }
        folderIndexIsStale = false
        folderIndex = await Task.detached(priority: .userInitiated) { () -> [FolderIndexEntry] in
            guard let rows = try? queries.mediaPlacePaths() else { return [] }
            var byFolder: [String: (Set<Int64>, Int)] = [:]
            for row in rows {
                let folder = (row.path as NSString).deletingLastPathComponent
                var entry = byFolder[folder] ?? ([], 0)
                entry.0.insert(row.placeID)
                entry.1 += 1
                byFolder[folder] = entry
            }
            return byFolder.map { path, value in
                FolderIndexEntry(path: path, name: (path as NSString).lastPathComponent, placeIDs: value.0, mediaCount: value.1)
            }
        }.value
    }

    public func search(_ query: String) -> [SearchResult] {
        PerfLog.measure("AppModel.search", slowMs: 12, detail: "len=\(query.count)") {
            SearchEngine.search(query, places: places, trips: allTrips(), folders: folderIndex,
                                placeNotes: placeAnnotations.compactMapValues(\.note))
        }
    }

    /// Acts on a search result: shows it on the map (adjusting the filter if it's hidden).
    public func open(_ result: SearchResult) {
        showSearch = false
        switch result {
        case .place(_, _, let list):
            guard let place = list.first(where: { filter.matches(month: $0.month) }) ?? list.first else { return }
            if !filter.matches(month: place.month) { filter = PlaceFilter() }
            showTripsPanel = false
            selectedPlaceID = place.id
        case .trip(let trip):
            if !trips.contains(where: { $0.id == trip.id }) { filter = PlaceFilter() }
            focusTrip(trips.first { $0.id == trip.id } ?? trip)
            showTripsPanel = true
            selectedPlaceID = nil
        case .month(let year, let month, _, _):
            filter = PlaceFilter(years: year.map { [$0] } ?? [], months: month.map { [$0] } ?? [])
        case .day(_, let hits):
            guard !hits.isEmpty else { return }
            if hits.contains(where: { !filter.matches(month: $0.month) }) { filter = PlaceFilter() }
            if hits.count == 1 { selectedPlaceID = hits[0].id }
            else { mapZoomRequest = hits.map { Coordinate(latitude: $0.latitude, longitude: $0.longitude) } }
        case .folder(_, let ids, _):
            let hits = places.filter { ids.contains($0.id) }
            guard !hits.isEmpty else { return }
            if hits.contains(where: { !filter.matches(month: $0.month) }) { filter = PlaceFilter() }
            if hits.count == 1 { selectedPlaceID = hits[0].id }
            else { mapZoomRequest = hits.map { Coordinate(latitude: $0.latitude, longitude: $0.longitude) } }
        }
    }

    /// - Parameter dataChanged: false when only the filter changed (all trips stay the same).
    private func rebuildTrips(dataChanged: Bool = true) {
        PerfLog.measure("AppModel.rebuildTrips", slowMs: 12, detail: "dataChanged=\(dataChanged)") {
            if dataChanged { cachedAllTrips = assembleTrips() }
            let filter = self.filter
            let new = filter.isActive ? assembleTrips { filter.matches(month: $0.month) } : cachedAllTrips
            if new != trips { trips = new }
            if let id = selectedTripID, !trips.contains(where: { $0.id == id }) { selectedTripID = nil }
        }
    }

    /// The trip to emphasise: the one picked in the Trips menu, else the trip containing the
    /// selected place (the latest one if the place appears in several).
    public func focusedTrip(in trips: [Trip]) -> Trip? {
        if let id = selectedTripID, let trip = trips.first(where: { $0.id == id }) { return trip }
        guard let place = selectedPlaceID else { return nil }
        return trips.last { $0.placeIDs.contains(place) }
    }

    /// Places of the current filter in capture order, for drawing the route.
    public var routeCoordinates: [Coordinate] {
        filteredPlaces.map { Coordinate(latitude: $0.latitude, longitude: $0.longitude) }
    }

    // MARK: Lifecycle

    /// Opens (or creates) the library database and loads everything. Call once at launch.
    public func load(databaseURL: URL? = nil) {
        PerfLog.startWatchdog()
        let start = ContinuousClock.now
        do {
            // TLE_LIBRARY_PATH lets you open a different library (e.g. a test database).
            let override = ProcessInfo.processInfo.environment["TLE_LIBRARY_PATH"].map { URL(fileURLWithPath: $0) }
            let store = try (databaseURL ?? override).map { try LibraryStore(url: $0) } ?? LibraryStore.openDefault()
            self.store = store
            self.queries = try store.makeQueries()
            self.service = LibraryService(store: store)
            if let saved = try? store.setting(AppSettings.settingsKey, as: AppSettings.self) { settings = saved }
            if let saved = try? store.setting(TripName.settingsKey, as: [TripName].self) { tripNames = saved }
            if let saved = try? store.setting(PlaceAnnotation.settingsKey, as: [PlaceAnnotation].self) { savedPlaceAnnotations = saved }
            if let saved = try? store.setting(PlaceFilter.settingsKey, as: PlaceFilter.self) { filter = saved }
            if let saved = try? store.setting(MCPSettings.allowWritesKey, as: Bool.self) { mcpAllowWrites = saved }
            reload()
            let env = ProcessInfo.processInfo.environment
            if env["TLE_SHOW_RECAP"] == "1" { self.showRecapPoster = true }
            if env["TLE_SHOW_STATS"] == "1" { self.showStats = true }
            if env["TLE_SHOW_SEARCH"] == "1" { self.showSearch = true }
            if env["TLE_SHOW_TRIPS"] == "1" { self.showTripsPanel = true }
            if let pid = env["TLE_SELECT_PLACE"].flatMap({ Int64($0) }) { self.selectedPlaceID = pid }
            observeDriveMounts()
            startVisualIndexIfEnabled()
            PerfLog.event("MODEL", String(format: "load complete %.1fms places=%d trips=%d", PerfLog.elapsedMs(since: start), places.count, trips.count))
        } catch {
            alertMessage = "Could not open the library: \(error.localizedDescription)"
        }
    }

    /// Re-reads folders, places and status from the database.
    public func reload() {
        guard let queries else { return }
        PerfLog.measure("AppModel.reload", slowMs: 0, detail: "places=\(places.count) trips=\(trips.count)") {
            do {
                // Reloads often find nothing new (app activation, naming progress): keep the old arrays
                // so views watching them don't redraw.
                let newPlaces = try queries.allPlaces()
                if newPlaces != places { places = newPlaces }
                let newTimeline = try queries.visitTimeline()
                if newTimeline != timeline { timeline = newTimeline }
                matchPlaceAnnotations()
                folderIndexIsStale = true
                refreshFilteredPlaces()
                rebuildTrips()
                libraryStatus = try queries.libraryStatus()
                folders = libraryStatus?.folders ?? []
                let years = Array(Set(places.compactMap { Int($0.month.prefix(4)) })).sorted()
                if years != availableYears { availableYears = years }
                if let id = selectedPlaceID, !places.contains(where: { $0.id == id }) { selectedPlaceID = nil }
                Task { await refreshFolderIndexCounts() }
            } catch {
                alertMessage = "Could not read the library: \(error.localizedDescription)"
            }
        }
    }

    /// Called when the app comes to the front: picks up changes other processes made while it was
    /// in the background (e.g. an AI agent renaming places through `tle mcp`).
    public func reloadAfterActivation() {
        guard let queries, !isScanning else { return }
        // Read off the main actor (~40 ms) and only reload when something actually changed.
        Task {
            let fresh = await Task.detached(priority: .userInitiated) {
                try? (queries.allPlaces(), queries.visitTimeline(), queries.libraryStatus())
            }.value
            guard let fresh, !isScanning else { return }
            if fresh.0 != places || fresh.1 != timeline || fresh.2 != libraryStatus { reload() }
        }
    }

    // MARK: Queries for features

    /// Every media item of a place, in capture order.
    public func media(inPlace placeID: Int64) -> [MediaSummary] {
        (try? queries?.media(inPlace: placeID)) ?? []
    }

    /// Same as `media(inPlace:)` but runs the query off the main actor (large places).
    public func loadMedia(inPlace placeID: Int64) async -> [MediaSummary] {
        guard let queries else { return [] }
        return await PerfLog.measureAsync("AppModel.loadMedia", slowMs: 25, detail: "place=\(placeID)") {
            await Task.detached(priority: .userInitiated) {
                (try? queries.media(inPlace: placeID)) ?? []
            }.value
        }
    }

    public func yearSummary(year: Int) -> YearSummary? {
        try? queries?.yearSummary(year: year)
    }

    /// True when the file exists right now (its drive is mounted).
    public func isAvailable(path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    // MARK: Folders

    public func addFolders(_ urls: [URL], scanAfterAdding: Bool = true) {
        guard let service else { return }
        var added: [String] = []
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            do { added.append(try service.addFolder(url: url).path) } catch {
                alertMessage = "Could not add \(url.path): \(error.localizedDescription)"
            }
        }
        reload()
        if scanAfterAdding, !added.isEmpty { startScan(folders: added) }
    }

    public func removeFolder(path: String) {
        guard let service, !isScanning else { return }
        stopNaming()
        do {
            try service.removeFolder(path: path, settings: settings.scan)
            reload()
        } catch {
            alertMessage = "Could not remove \(path): \(error.localizedDescription)"
        }
    }

    /// Shows an open panel for choosing folders, then adds and scans them.
    public func presentAddFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose trip folders to add to the library"
        if panel.runModal() == .OK { addFolders(panel.urls) }
    }

    // MARK: Scanning

    /// Scans the given folders (all library folders when nil). Offline folders are skipped.
    public func startScan(folders: [String]? = nil) {
        guard let service, !isScanning else { return }
        // Stop naming and indexing before scanning: rebuildPlaces reassigns place row IDs, and
        // indexing reads the same drives and media rows. Both resume after the scan.
        stopNaming()
        cancelVisualIndex()
        let handle: ScanHandle
        do { handle = try service.startScan(folders: folders, settings: settings.scan) } catch {
            alertMessage = "Could not start the scan: \(error.localizedDescription)"
            return
        }
        scanHandle = handle
        scanState = ScanState(isRunning: true, progress: ScanProgress(phase: .scanning), summary: nil, wasCancelled: false, error: nil)
        let settingsSnapshot = settings.scan

        scanTask = Task { [weak self] in
            // Live map: rebuild places every ~1,500 processed files while reading.
            var lastRebuildAt = 0
            for await progress in handle.progress {
                guard let self else { return }
                self.scanState?.progress = progress
                if progress.phase == .reading, progress.filesDone - lastRebuildAt >= 1_500 {
                    lastRebuildAt = progress.filesDone
                    let service = self.service
                    await Task.detached { _ = try? service?.rebuildPlaces(settings: settingsSnapshot) }.value
                    self.reload()
                }
            }
            do {
                let summary = try await handle.summary
                self?.scanState?.summary = summary
                self?.scanState?.progress.phase = .done
            } catch is CancellationError {
                self?.scanState?.wasCancelled = true
                self?.scanState?.progress.phase = .cancelled
                // Keep what was read: rebuild places from the saved records.
                let service = self?.service
                await Task.detached { _ = try? service?.rebuildPlaces(settings: settingsSnapshot) }.value
            } catch {
                self?.scanState?.error = error.localizedDescription
            }
            self?.scanState?.isRunning = false
            self?.scanHandle = nil
            self?.reload()
            while self?.namingTask != nil { try? await Task.sleep(for: .milliseconds(50)) }
            self?.startNamingIfEnabled()
            // The cancelled indexer may still be winding down; start once it has.
            while self?.visualIndexTask != nil { try? await Task.sleep(for: .milliseconds(200)) }
            self?.startVisualIndexIfEnabled()
        }
    }

    public func cancelScan() {
        scanHandle?.cancel()
    }

    public func dismissScanSummary() {
        if scanState?.isRunning == false { scanState = nil }
    }

    // MARK: Place names

    public func renamePlace(id: Int64, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let store, !trimmed.isEmpty else { return }
        do {
            try store.renamePlace(id: id, name: trimmed)
            reload()
        } catch {
            alertMessage = "Could not rename the place: \(error.localizedDescription)"
        }
    }

    /// Starts background reverse geocoding for unnamed places (if enabled in settings).
    public func startNamingIfEnabled() {
        guard settings.geocodingEnabled, !isScanning, namingTask == nil, let store else { return }
        let namer = PlaceNamer(store: store)
        namingState = NamingState(isRunning: true, named: 0, total: 0)
        let (updates, continuation) = AsyncStream.makeStream(of: (Int, Int).self, bufferingPolicy: .bufferingNewest(1))
        namingTask = Task { [weak self] in
            let naming = Task.detached {
                _ = await namer.nameUnnamedPlaces { named, total in continuation.yield((named, total)) }
                continuation.finish()
            }
            await withTaskCancellationHandler {
                for await (named, total) in updates {
                    self?.namingState = NamingState(isRunning: true, named: named, total: total)
                    if named % 5 == 0 { self?.reload() }
                }
            } onCancel: {
                naming.cancel()
            }
            self?.namingState = nil
            self?.namingTask = nil
            self?.reload()
        }
    }

    public func stopNaming() {
        namingTask?.cancel()
    }

    /// Clears geocoder-assigned place names (keeping manual names) and looks them up again.
    public func refreshPlaceNames() {
        guard settings.geocodingEnabled, !isScanning, let store else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.stopNamingAndWait()
            guard !self.isScanning else { return }
            do {
                _ = try store.clearAutomaticPlaceNames()
                self.reload()
                self.startNamingIfEnabled()
            } catch {
                self.alertMessage = "Could not refresh place names: \(error.localizedDescription)"
            }
        }
    }

    private func stopNamingAndWait() async {
        guard let task = namingTask else { return }
        task.cancel()
        await task.value
    }

    // MARK: Trip names

    /// Names a trip (an empty name removes it). Saved with the trip's dates so it survives
    /// rescans that slightly change where the trip starts or ends.
    public func renameTrip(_ trip: Trip, to name: String) {
        updateTripAnnotation(trip) { $0.name = name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Trip journal note (empty removes it).
    public func setTripNote(_ trip: Trip, _ note: String) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        updateTripAnnotation(trip) { $0.note = trimmed.isEmpty ? nil : trimmed }
    }

    /// Trip cover photo (nil removes it).
    public func setTripCover(_ trip: Trip, path: String?) {
        updateTripAnnotation(trip) { $0.coverPath = path }
    }

    private func updateTripAnnotation(_ trip: Trip, _ change: (inout TripName) -> Void) {
        let existing = trip.annotationIndex.flatMap { tripNames.indices.contains($0) ? $0 : nil }
        var entry = existing.map { tripNames[$0] } ?? TripName(start: trip.start, end: trip.end, name: "")
        change(&entry)
        if entry.folder == nil {    // a created trip keeps the dates the user chose
            entry.start = trip.start
            entry.end = trip.end
        }
        if let i = existing {
            if entry.isEmpty { tripNames.remove(at: i) } else { tripNames[i] = entry }
        } else if !entry.isEmpty {
            tripNames.append(entry)
        }
        persist(tripNames, key: TripName.settingsKey)
        rebuildTrips()
    }

    /// Creates a trip from the photos in `folder` taken between the two days (inclusive).
    /// A folder outside the library is added and scanned first.
    public func createTrip(name: String, from start: Date, to end: Date, folder: URL) {
        let path = folder.standardizedFileURL.path
        let days = [start, end].map { LocalDateTime(date: $0).dayKey }
        tripNames.append(TripName(start: "\(days[0])T00:00:00", end: "\(days[1])T23:59:59",
                                  name: name.trimmingCharacters(in: .whitespacesAndNewlines), folder: path))
        persist(tripNames, key: TripName.settingsKey)
        if folders.contains(where: { path == $0.path || path.hasPrefix($0.path + "/") }) {
            rebuildTrips()
        } else {
            addFolders([folder])
        }
    }

    /// Deletes a trip the user created (its photos are untouched).
    public func deleteTrip(_ trip: Trip) {
        guard trip.folder != nil, let i = trip.annotationIndex, tripNames.indices.contains(i) else { return }
        tripNames.remove(at: i)
        persist(tripNames, key: TripName.settingsKey)
        rebuildTrips()
    }

    // MARK: Place notes and covers

    /// Note and cover for a place (matched to the current place ids on every reload).
    public func annotation(for placeID: Int64) -> PlaceAnnotation? { placeAnnotations[placeID] }

    /// Place ("stop") note, e.g. "best dosa here" (empty removes it).
    public func setPlaceNote(_ place: PlaceSummary, _ note: String) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        updatePlaceAnnotation(place) { $0.note = trimmed.isEmpty ? nil : trimmed }
    }

    /// Place cover photo (nil removes it).
    public func setPlaceCover(_ place: PlaceSummary, path: String?) {
        updatePlaceAnnotation(place) { $0.coverPath = path }
    }

    private func updatePlaceAnnotation(_ place: PlaceSummary, _ change: (inout PlaceAnnotation) -> Void) {
        let existing = placeAnnotationIndex[place.id].flatMap { savedPlaceAnnotations.indices.contains($0) ? $0 : nil }
        var entry = existing.map { savedPlaceAnnotations[$0] }
            ?? PlaceAnnotation(clusterID: place.clusterID, month: place.month, latitude: place.latitude, longitude: place.longitude)
        change(&entry)
        entry.clusterID = place.clusterID
        entry.month = place.month
        entry.latitude = place.latitude
        entry.longitude = place.longitude
        if let i = existing {
            if entry.isEmpty { savedPlaceAnnotations.remove(at: i) } else { savedPlaceAnnotations[i] = entry }
        } else if !entry.isEmpty {
            savedPlaceAnnotations.append(entry)
        }
        persist(savedPlaceAnnotations, key: PlaceAnnotation.settingsKey)
        matchPlaceAnnotations()
    }

    private func matchPlaceAnnotations() {
        let matched = PlaceAnnotationMatcher.match(savedPlaceAnnotations, to: places)
        if matched != placeAnnotationIndex { placeAnnotationIndex = matched }
        let annotations = matched.compactMapValues { savedPlaceAnnotations.indices.contains($0) ? savedPlaceAnnotations[$0] : nil }
        if annotations != placeAnnotations { placeAnnotations = annotations }
    }

    // MARK: Import / export

    public func presentExportPanel() {
        guard let store else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Travel Locations.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try LibraryInterchange.exportLibrary(store: store, to: url)
            alertMessage = "Exported the library to \(url.lastPathComponent)."
        } catch {
            alertMessage = "Export failed: \(error.localizedDescription)"
        }
    }

    /// - Parameter legacy: true to import the Python web app's `travel_data.json`.
    public func presentImportPanel(legacy: Bool) {
        guard let store, !isScanning else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = legacy ? "Choose travel_data.json from the Python app (python_code/data)"
                               : "Choose a library file exported from Travel Location Extractor"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let settings = self.settings.scan
        Task { [weak self] in
            await self?.stopNamingAndWait()
            let result = await Task.detached { () -> Result<ImportSummary, Error> in
                Result {
                    legacy ? try LibraryInterchange.importLegacyTravelData(store: store, from: url, settings: settings)
                           : try LibraryInterchange.importLibrary(store: store, from: url, settings: settings)
                }
            }.value
            switch result {
            case .success(let s):
                self?.alertMessage = "Imported \(s.mediaImported) files, \(s.foldersAdded) folders, \(s.placesNamed) place names."
                    + (s.notes.isEmpty ? "" : "\n" + s.notes.joined(separator: "\n"))
            case .failure(let error):
                self?.alertMessage = "Import failed: \(error.localizedDescription)"
            }
            self?.reload()
        }
    }

    // MARK: Finder

    public func revealInFinder(paths: [String]) {
        let urls = paths.filter(isAvailable(path:)).map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { alertMessage = "The file is on a drive that isn't connected."; return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: Persistence

    private func persist<T: Encodable>(_ value: T, key: String) {
        try? store?.setSetting(key, value)
    }
}
