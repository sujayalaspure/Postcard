// State of the recap sheet: options, computed data, the map image and the thumbnails.

import AppCore
import AppKit
import Observation
import SwiftUI
import TLEModels

struct MapKey: Hashable {
    var version: Int
    var aspect: PosterAspect
    var theme: String
    var routes: Bool
}

private struct BaseKey: Hashable {
    var version: Int
    var width: Double
    var height: Double
    var dark: Bool
}

enum ExportState: Equatable {
    case idle
    case working(String)
    case done(URL)
    case failed(String)
}

@MainActor
@Observable
final class RecapController {
    var year = 0
    var customTitle = ""
    var subtitle = ""
    var theme: PosterTheme = .paper
    var aspect: PosterAspect = .portrait
    var showMosaic = true
    var showRoutes = true

    private(set) var data: PosterData?
    private(set) var dataVersion = 0
    private(set) var mapImage: CGImage?
    private(set) var photos: [CGImage?] = []
    private(set) var isLoadingData = false
    private(set) var isLoadingPhotos = false
    private(set) var isRenderingMap = false
    var export: ExportState = .idle

    private var mapRenderedKey: MapKey?
    @ObservationIgnored private var baseCache: [BaseKey: MapBase] = [:]
    private var mapToken = UUID()
    @ObservationIgnored private var sharePicker: NSSharingServicePicker?

    var title: String { customTitle.trimmingCharacters(in: .whitespaces).isEmpty ? "My \(year) in travel" : customTitle }
    var mapKey: MapKey { MapKey(version: dataVersion, aspect: aspect, theme: theme.id, routes: showRoutes) }
    var isBusy: Bool { isLoadingData || isRenderingMap || isExporting }
    var isExporting: Bool { if case .working = export { return true } else { return false } }

    /// The single year of the active filter, else the latest year with data.
    func chooseInitialYear(model: AppModel) {
        guard year == 0 else { return }
        if model.filter.years.count == 1, let y = model.filter.years.first, model.availableYears.contains(y) {
            year = y
        } else {
            year = model.availableYears.last ?? Calendar.current.component(.year, from: Date())
        }
    }

    var content: PosterContent {
        PosterContent(
            year: year, title: title, subtitle: subtitle.trimmingCharacters(in: .whitespaces),
            data: data, theme: theme, aspect: aspect, showMosaic: showMosaic,
            mapImage: mapImage, photos: isLoadingPhotos ? photos : photos.compactMap { $0 })
    }

    // MARK: Data

    /// Trips and stats for `year`, then the photos. Trip names: see `tripNames` below.
    func loadYear(model: AppModel) async {
        let year = self.year
        guard year != 0 else { return }
        isLoadingData = true
        photos = []
        let prefix = "\(year)-"
        let allPlaces = model.places
        let summary = await model.loadYearSummary(year: year)
        guard !Task.isCancelled else { return }
        // The year's trips with saved names applied, independent of the sidebar filter.
        let trips = model.trips(forYear: year)
        var names: [String: String] = [:]
        for trip in trips { if let n = trip.name { names[trip.id] = n } }
        let tripNames = names

        let result = await Task.detached(priority: .userInitiated) {
            let places = allPlaces.filter { $0.month.hasPrefix(prefix) }
            return PosterData.build(year: year, places: places, summary: summary, trips: trips, tripNames: tripNames)
        }.value
        guard !Task.isCancelled else { return }
        data = result
        dataVersion += 1
        isLoadingData = false
        await loadPhotos(model: model, data: result)
    }

    private func loadPhotos(model: AppModel, data: PosterData) async {
        isLoadingPhotos = true
        defer { isLoadingPhotos = false }
        let paths = await RecapPhotoPicker.pick(model: model, data: data)
        guard !Task.isCancelled else { return }
        var loaded: [CGImage?] = Array(repeating: nil, count: paths.count)
        await withTaskGroup(of: (Int, CGImage?).self) { group in
            for (i, path) in paths.enumerated() {
                group.addTask { (i, await RecapThumbnails.image(path: path)) }
            }
            for await (i, image) in group where !Task.isCancelled && i < loaded.count {
                loaded[i] = image
            }
        }
        guard !Task.isCancelled else { return }
        photos = loaded
    }

    // MARK: Map

    func renderMap() async {
        guard let data else { return }
        let key = mapKey
        let token = UUID()
        mapToken = token
        isRenderingMap = true
        defer { if mapToken == token { isRenderingMap = false } }

        let size = aspect.mapSize
        let baseKey = BaseKey(version: dataVersion, width: size.width, height: size.height, dark: theme.isDark)
        let base: MapBase
        if let cached = baseCache[baseKey] {
            base = cached
        } else {
            let coords = data.places.map { Coordinate(latitude: $0.latitude, longitude: $0.longitude) }
            base = await RecapMap.makeBase(coordinates: coords, size: size, dark: theme.isDark)
            guard !Task.isCancelled else { return }
            if baseCache.count >= 6 { baseCache.removeAll(keepingCapacity: true) }
            baseCache[baseKey] = base
        }
        let style = MapDrawStyle(theme: theme)
        let places = data.places
        let trips = showRoutes ? data.trips : []
        let image = await Task.detached(priority: .userInitiated) {
            RecapMap.compose(base: base, places: places, trips: trips, style: style)
        }.value
        guard !Task.isCancelled else { return }
        mapImage = image
        mapRenderedKey = key
    }

    // MARK: Export

    /// Waits for data, map and photos to be current.
    private func waitUntilReady() async {
        for _ in 0..<300 where isLoadingData || isLoadingPhotos { try? await Task.sleep(for: .milliseconds(100)) }
        for _ in 0..<300 where isRenderingMap { try? await Task.sleep(for: .milliseconds(100)) }
        if mapRenderedKey != mapKey { await renderMap() }
    }

    func exportPNG() {
        guard !isExporting, let data, !data.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Travel Recap \(year).png"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        export = .working("Rendering PNG…")
        Task {
            await waitUntilReady()
            await Task.yield()
            guard let image = RecapExporter.renderImage(content) else { export = .failed("Could not render the poster."); return }
            export = .working("Saving PNG…")
            let error = await Task.detached { RecapExporter.writePNG(image, to: url) }.value
            export = error.map { .failed($0) } ?? .done(url)
        }
    }

    func exportPDF() {
        guard !isExporting, let data, !data.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Travel Recap \(year).pdf"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        export = .working("Rendering PDF…")
        Task {
            await waitUntilReady()
            await Task.yield()
            let ok = RecapExporter.writePDF(content, to: url)
            export = ok ? .done(url) : .failed("Could not write the PDF.")
        }
    }

    /// Renders the PNG to a temporary file and opens the system share picker next to `anchor`.
    func share(from anchor: NSView?) {
        guard !isExporting, let data, !data.isEmpty, let anchor else { return }
        export = .working("Preparing to share…")
        Task {
            await waitUntilReady()
            await Task.yield()
            guard let image = RecapExporter.renderImage(content) else { export = .failed("Could not render the poster."); return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Travel Recap \(year).png")
            let error = await Task.detached { RecapExporter.writePNG(image, to: url) }.value
            if let error { export = .failed(error); return }
            export = .idle
            let picker = NSSharingServicePicker(items: [url])
            sharePicker = picker
            picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
    }
}
