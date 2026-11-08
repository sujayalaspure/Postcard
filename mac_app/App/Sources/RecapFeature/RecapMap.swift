// The poster's map: an MKMapSnapshotter base image, then routes and place dots drawn on top
// with Core Graphics (SwiftUI's Map cannot be rendered by ImageRenderer).
//
// Two stages so toggling routes or changing the theme colours does not fetch tiles again:
//   makeBase : choose the visible MKMapRect and take the snapshot (async, off the main thread)
//   compose  : draw trips and dots on the base image (cheap)

import AppCore
import AppKit
import CoreGraphics
import MapKit
import TLEModels

struct MapBase: @unchecked Sendable {
    var image: CGImage?          // nil when the snapshot failed; compose draws on a flat colour
    var rect: MKMapRect
    var size: CGSize             // points
}

struct MapDrawStyle: Sendable {
    var dotRGB: [Double]
    var fallbackRGB: [Double]
    var routeRGB: [[Double]]

    init(theme: PosterTheme) {
        func rgb(_ hex: UInt32) -> [Double] {
            [Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255]
        }
        dotRGB = rgb(theme.accentHex)
        fallbackRGB = rgb(theme.mapFallbackHex)
        routeRGB = RecapPalette.routeHex.map(rgb)
    }
}

enum RecapMap {
    // MARK: Visible region

    /// The map rectangle that covers `coordinates` with padding, shaped to `aspect` (width / height).
    /// Handles one place (minimum zoom), no places (whole world) and the date line (the smallest
    /// arc of longitude containing every place, which may extend past 180 degrees).
    static func visibleRect(coordinates: [Coordinate], aspect: Double) -> MKMapRect {
        let world = MKMapSize.world
        guard !coordinates.isEmpty else {
            let w = world.width, h = w / aspect
            return MKMapRect(x: 0, y: max(0, (world.height - h) / 2), width: w, height: min(h, world.height))
        }
        let lons = coordinates.map { $0.longitude }.sorted()
        // The largest empty gap on the circle of longitudes is the part we leave out.
        var startIndex = 0
        var largestGap = lons[0] + 360 - lons[lons.count - 1]
        for i in 1..<max(lons.count, 1) where lons[i] - lons[i - 1] > largestGap {
            largestGap = lons[i] - lons[i - 1]
            startIndex = i
        }
        let startLon = lons[startIndex]
        let spanLon = lons.count > 1 ? 360 - largestGap : 0

        func y(_ lat: Double) -> Double {
            MKMapPoint(CLLocationCoordinate2D(latitude: max(-84, min(84, lat)), longitude: 0)).y
        }
        let top = y(coordinates.map { $0.latitude }.max()!)
        let bottom = y(coordinates.map { $0.latitude }.min()!)
        var width = spanLon / 360 * world.width
        var height = bottom - top
        var centerX = (startLon + 180) / 360 * world.width + width / 2
        let centerY = (top + bottom) / 2

        // Padding and a minimum extent (about 40 km) so one place still gets a sensible map.
        let minWidth = 0.4 / 360 * world.width
        width = max(width * 1.35, minWidth)
        height = max(height * 1.35, minWidth / aspect)
        // Fit the target aspect.
        if width / height < aspect { width = height * aspect } else { height = width / aspect }
        if width > world.width { width = world.width; height = width / aspect }
        if height > world.height { height = world.height; width = height * aspect }
        centerX = centerX.truncatingRemainder(dividingBy: world.width)
        let originY = min(max(0, centerY - height / 2), world.height - height)
        return MKMapRect(x: centerX - width / 2, y: originY, width: width, height: height)
    }

    /// Position of a coordinate in the snapshot, in points with a top-left origin. Unlike
    /// `MKMapSnapshotter.Snapshot.point(for:)` this wraps across the date line, and it does not
    /// depend on the platform's y direction (on macOS `point(for:)` is bottom-left based).
    static func point(for coordinate: Coordinate, in rect: MKMapRect, size: CGSize) -> CGPoint {
        let world = MKMapSize.world.width
        let lat = max(-84, min(84, coordinate.latitude))
        let mp = MKMapPoint(CLLocationCoordinate2D(latitude: lat, longitude: coordinate.longitude))
        var x = mp.x
        while x < rect.minX { x += world }
        while x - world >= rect.minX { x -= world }
        return CGPoint(x: (x - rect.minX) / rect.width * size.width,
                       y: (mp.y - rect.minY) / rect.height * size.height)
    }

    // MARK: Stage 1: snapshot

    static func makeBase(coordinates: [Coordinate], size: CGSize, dark: Bool) async -> MapBase {
        let rect = visibleRect(coordinates: coordinates, aspect: size.width / size.height)
        let options = MKMapSnapshotter.Options()
        options.mapRect = rect
        options.size = size
        options.mapType = .mutedStandard
        options.pointOfInterestFilter = .excludingAll
        options.showsBuildings = false
        options.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        var image: CGImage?
        do {
            let snapshot = try await MKMapSnapshotter(options: options).start()
            image = snapshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        } catch {
            image = nil
        }
        return MapBase(image: image, rect: rect, size: size)
    }

    // MARK: Stage 2: draw routes and dots

    static func compose(base: MapBase, places: [PlaceSummary], trips: [Trip], style: MapDrawStyle) -> CGImage? {
        let size = base.size
        let scale = max(2, base.image.map { Double($0.width) / size.width } ?? 2)
        let pxW = Int((size.width * scale).rounded()), pxH = Int((size.height * scale).rounded())
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return base.image }
        ctx.interpolationQuality = .high
        let full = CGRect(x: 0, y: 0, width: pxW, height: pxH)
        if let image = base.image {
            ctx.draw(image, in: full)
        } else {
            let f = style.fallbackRGB
            ctx.setFillColor(red: f[0], green: f[1], blue: f[2], alpha: 1)
            ctx.fill(full)
        }
        // Top-left origin in points from here on.
        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        func project(_ c: Coordinate) -> CGPoint { point(for: c, in: base.rect, size: size) }

        // Routes: a white casing under a coloured line, quadratic arcs between consecutive stops.
        for trip in trips {
            let rgb = style.routeRGB[trip.colorIndex % style.routeRGB.count]
            let path = CGMutablePath()
            var previous: CGPoint?
            for stop in trip.stops {
                let p = project(stop.coordinate)
                if let a = previous {
                    if path.isEmpty { path.move(to: a) }
                    addArc(to: path, from: a, to: p)
                }
                previous = p
            }
            ctx.addPath(path)
            ctx.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.95)
            ctx.setLineWidth(7)
            ctx.strokePath()
            ctx.addPath(path)
            ctx.setStrokeColor(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
            ctx.setLineWidth(3.6)
            ctx.strokePath()
        }

        // Place dots, sized by media count; big ones first so small ones stay visible on top.
        let maxCount = Double(max(1, places.map(\.mediaCount).max() ?? 1))
        let dot = style.dotRGB
        for place in places.sorted(by: { $0.mediaCount > $1.mediaCount }) {
            let p = project(Coordinate(latitude: place.latitude, longitude: place.longitude))
            guard p.x > -20, p.x < size.width + 20, p.y > -20, p.y < size.height + 20 else { continue }
            let r = 3.5 + 7.5 * (Double(place.mediaCount) / maxCount).squareRoot()
            let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(red: dot[0], green: dot[1], blue: dot[2], alpha: 0.9)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.95)
            ctx.setLineWidth(1.6)
            ctx.strokeEllipse(in: rect)
        }
        return ctx.makeImage()
    }

    /// Appends a gentle arc (quadratic Bezier bowed to one side) from `a` to `b`; the path is
    /// already at `a`. Same shape as the in-app route.
    private static func addArc(to path: CGMutablePath, from a: CGPoint, to b: CGPoint, bow: CGFloat = 0.18) {
        let dx = b.x - a.x, dy = b.y - a.y
        guard (dx * dx + dy * dy) > 0.25 else { return }
        let control = CGPoint(x: (a.x + b.x) / 2 - dy * bow, y: (a.y + b.y) / 2 + dx * bow)
        path.addQuadCurve(to: b, control: control)
    }
}
