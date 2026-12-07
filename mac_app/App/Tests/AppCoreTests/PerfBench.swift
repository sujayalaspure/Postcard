// Opt-in timings against a real library copy (never the live one):
//   TLE_BENCH_DB=/path/to/copy.sqlite swift test --filter PerfBench
// Prints medians; asserts nothing about speed.

import AppKit
import Foundation
import SwiftUI
import Testing
import TLEModels
@testable import AppCore
@testable import MapFeature

private let benchDB = ProcessInfo.processInfo.environment["TLE_BENCH_DB"]

@MainActor
private func median(_ runs: Int = 7, _ body: () -> Void) -> Double {
    var times: [Double] = []
    for _ in 0..<runs {
        let start = ContinuousClock.now
        body()
        let d = ContinuousClock.now - start
        times.append(Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)
    }
    return times.sorted()[runs / 2]
}

@MainActor
private func host<V: View>(_ view: V, model: AppModel, size: NSSize) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: view.environment(model))
    window.contentView?.layoutSubtreeIfNeeded()
    return window
}

@MainActor
@Test(.enabled(if: benchDB != nil)) func perfBench() throws {
    let copy = FileManager.default.temporaryDirectory.appendingPathComponent("tle-bench-\(UUID().uuidString).sqlite")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: benchDB!), to: copy)
    var report: [String] = []
    func log(_ name: String, _ ms: Double) { report.append(String(format: "%-34@ %8.2f ms", name as NSString, ms)) }

    let model = AppModel()
    let loadStart = ContinuousClock.now
    model.load(databaseURL: copy)
    let loadMs = Double((ContinuousClock.now - loadStart).components.attoseconds) / 1e15
        + Double((ContinuousClock.now - loadStart).components.seconds) * 1000
    log("load (open + reload)", loadMs)
    log("reload()", median(5) { model.reload() })

    let filters = [PlaceFilter(), PlaceFilter(years: [2025], months: []), PlaceFilter(years: [2026], months: [3, 4])]
    var i = 0
    log("filter change (model)", median(9) { model.filter = filters[i % 3]; i += 1 })
    for f in filters {      // cached filter results match a fresh computation
        model.filter = f
        #expect(model.filteredPlaces == model.places.filter { f.matches(month: $0.month) })
        #expect(model.trips.count <= model.allTrips().count)
    }
    model.filter = PlaceFilter()
    #expect(model.trips == model.allTrips())
    log("trips(forYear:) (recap)", median { _ = model.trips(forYear: 2025) })
    for q in ["goa", "2025", "kerala trip", "dec 2024"] {
        log("search \"\(q)\"", median { _ = model.search(q) })
    }
    report.append("places \(model.places.count), filtered \(model.filteredPlaces.count), trips \(model.trips.count), timeline \(model.timeline.count)")

    // Views: first layout, then re-layout after a state change.
    let panelStart = ContinuousClock.now
    model.showTripsPanel = true
    let panel = host(TripsPanel(), model: model, size: NSSize(width: 400, height: 900))
    let d = ContinuousClock.now - panelStart
    log("Trips panel first layout", Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)
    i = 0
    log("Trips panel after filter change", median(9) {
        model.filter = filters[i % 3]; i += 1
        panel.contentView?.layoutSubtreeIfNeeded()
    })
    model.filter = PlaceFilter()
    panel.contentView = nil
    model.showTripsPanel = false

    let mapStart = ContinuousClock.now
    let map = host(MapScreen(), model: model, size: NSSize(width: 1200, height: 800))
    let m = ContinuousClock.now - mapStart
    log("Map first layout (all places)", Double(m.components.attoseconds) / 1e15 + Double(m.components.seconds) * 1000)
    let ids = model.filteredPlaces.prefix(20).map(\.id)
    i = 0
    log("Map re-eval (select place)", median(9) {
        model.selectedPlaceID = ids[i % ids.count]; i += 1
        map.contentView?.layoutSubtreeIfNeeded()
    })
    log("Map re-eval, toggle ⌘F only", median(9) {
        model.showSearch.toggle()
        map.contentView?.layoutSubtreeIfNeeded()
    })
    model.showSearch = false
    log("Map re-eval, toggle Trips panel", median(9) {
        model.showTripsPanel.toggle()
        map.contentView?.layoutSubtreeIfNeeded()
    })
    let saved = model.settings
    for (name, change) in [("routes off", { (s: inout AppSettings) in s.showRoute = false }),
                           ("pins", { (s: inout AppSettings) in s.markerStyle = .pins })] {
        change(&model.settings)
        map.contentView?.layoutSubtreeIfNeeded()
        i = 0
        log("Map re-eval, \(name)", median(9) {
            model.selectedPlaceID = ids[i % ids.count]; i += 1
            map.contentView?.layoutSubtreeIfNeeded()
        })
        model.settings = saved
    }
    i = 0
    log("Map after filter change", median(9) {
        model.filter = filters[i % 3]; i += 1
        map.contentView?.layoutSubtreeIfNeeded()
    })
    print("PERF\n" + report.map { "PERF " + $0 }.joined(separator: "\n"))
    try? FileManager.default.removeItem(at: copy)
}
