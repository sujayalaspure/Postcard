// Scroll-to-zoom for the map (Leaflet / Google Maps style): two-finger trackpad scroll and the
// mouse wheel zoom around the cursor instead of panning. Pinch, double-click and click-drag
// panning are untouched (MapKit still handles them).

import AppKit
import MapKit
import SwiftUI

/// Invisible view placed behind the map. It never takes mouse clicks; it only reports where
/// it is so scroll events over the map can be recognised and converted to map coordinates.
struct ScrollZoomCatcher: NSViewRepresentable {
    /// Called with the cursor position (SwiftUI-style local coordinates, y down) and a zoom
    /// factor (< 1 zooms in, > 1 zooms out).
    /// Off while something sits on top of the map (e.g. the ⌘F panel), so its scroll views
    /// get the scroll events instead of the map zooming underneath.
    var isEnabled = true
    var onZoom: (CGPoint, Double) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onZoom = onZoom
        view.isEnabled = isEnabled
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.onZoom = onZoom
        view.isEnabled = isEnabled
    }

    static func dismantleNSView(_ view: CatcherView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class CatcherView: NSView {
        var onZoom: ((CGPoint, Double) -> Void)?
        var isEnabled = true
        private var monitor: Any?

        override var isFlipped: Bool { true }                      // y down, like SwiftUI
        override func hitTest(_ point: NSPoint) -> NSView? { nil } // never steal clicks

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, self.isEnabled, let window = self.window, event.window === window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point) else { return event }
                // Let scroll views on top of the map (e.g. playback photo strip) handle their own scrolling.
                if let hit = window.contentView?.hitTest(event.locationInWindow),
                   Self.hasScrollViewAncestor(hit) {
                    return event
                }
                // Ignore the momentum tail of a trackpad flick to avoid overshooting.
                guard event.momentumPhase.isEmpty else { return nil }
                let delta = event.scrollingDeltaY
                guard delta != 0 else { return nil }
                // Trackpads report points (many small events); mouse wheels report lines.
                let perUnit = event.hasPreciseScrollingDeltas ? 0.012 : 0.18
                let factor = exp(-Double(delta) * perUnit)
                self.onZoom?(point, factor)
                return nil   // consume: don't let MapKit pan
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private static func hasScrollViewAncestor(_ view: NSView) -> Bool {
            var current: NSView? = view
            while let v = current {
                if v is NSScrollView { return true }
                current = v.superview
            }
            return false
        }
        // Monitors are removed when the view leaves its window or is dismantled by SwiftUI.
    }
}

enum ScrollZoomMath {
    static let minDistance = 250.0           // metres from the ground
    static let maxDistance = 40_000_000.0

    /// New camera after zooming by `factor` while keeping `anchor` (the coordinate under the
    /// cursor) fixed on screen.
    static func zoom(_ camera: MapCamera, by factor: Double, around anchor: CLLocationCoordinate2D?) -> MapCamera {
        let distance = min(max(camera.distance * factor, minDistance), maxDistance)
        let applied = distance / camera.distance
        var center = camera.centerCoordinate
        if let anchor {
            // Move the centre towards (zoom in) or away from (zoom out) the anchor so the anchor
            // stays under the cursor. Longitude difference is wrapped across the date line.
            var dLon = center.longitude - anchor.longitude
            if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
            let lat = anchor.latitude + (center.latitude - anchor.latitude) * applied
            var lon = anchor.longitude + dLon * applied
            if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
            center = CLLocationCoordinate2D(latitude: min(max(lat, -85), 85), longitude: lon)
        }
        return MapCamera(centerCoordinate: center, distance: distance, heading: camera.heading, pitch: camera.pitch)
    }
}
