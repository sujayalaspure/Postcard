// Travel-map style routes: each trip is its own coloured, curved line with a white casing.
// The focused trip (picked in the Trips menu, or the trip of the selected place) is drawn on
// top with numbered stops, a start flag and direction arrows; other trips fade back.

import AppCore
import MapKit
import SwiftUI
import TLEModels

enum TripStyle {
    /// Distinct, map-friendly colours (cycled by trip order).
    static let palette: [Color] = [
        Color(red: 0.93, green: 0.36, blue: 0.20),  // vermilion
        Color(red: 0.55, green: 0.27, blue: 0.85),  // violet
        Color(red: 0.05, green: 0.60, blue: 0.55),  // teal
        Color(red: 0.90, green: 0.20, blue: 0.50),  // magenta
        Color(red: 0.95, green: 0.62, blue: 0.10),  // amber
        Color(red: 0.20, green: 0.45, blue: 0.90),  // blue
        Color(red: 0.35, green: 0.65, blue: 0.20),  // green
        Color(red: 0.75, green: 0.35, blue: 0.20),  // rust
    ]

    static func color(_ trip: Trip) -> Color { palette[trip.colorIndex % palette.count] }
}

enum RouteGeometry {
    private struct CacheKey: Hashable {
        let stops: [TripStop]
    }

    private struct CachedRoute {
        let path: [CLLocationCoordinate2D]
        let arrows: [(id: Int, coordinate: CLLocationCoordinate2D, angle: Double)]
        let stopLabels: [StopLabel]
    }

    @MainActor
    private static var cache: [CacheKey: CachedRoute] = [:]

    @MainActor
    private static func cached(for trip: Trip) -> CachedRoute {
        let key = CacheKey(stops: trip.stops)
        if let hit = cache[key] { return hit }
        var points: [CLLocationCoordinate2D] = []
        var arrows: [(id: Int, coordinate: CLLocationCoordinate2D, angle: Double)] = []
        for (i, (a, b)) in zip(trip.stops, trip.stops.dropFirst()).enumerated() {
            let segment = arc(a.coordinate, b.coordinate)
            points.append(contentsOf: points.isEmpty ? segment : Array(segment.dropFirst()))
            if segment.count > 2 {
                let mid = segment[segment.count / 2], next = segment[segment.count / 2 + 1]
                let k = cos(mid.latitude * .pi / 180)
                let angle = atan2(-(next.latitude - mid.latitude), (next.longitude - mid.longitude) * k)
                arrows.append((i, mid, angle))
            }
        }
        let labels = buildStopLabels(for: trip)
        let entry = CachedRoute(path: points, arrows: arrows, stopLabels: labels)
        if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
        cache[key] = entry
        return entry
    }

    /// A gentle arc from `a` to `b` (quadratic Bézier bowed to one side), sampled as points.
    /// Distances use a local equirectangular projection, so arcs look even at any latitude.
    static func arc(_ a: Coordinate, _ b: Coordinate, bow: Double = 0.18, samples: Int = 16) -> [CLLocationCoordinate2D] {
        let k = cos((a.latitude + b.latitude) / 2 * .pi / 180)
        let ax = a.longitude * k, ay = a.latitude
        var bx = b.longitude * k
        // Take the short way across the date line.
        if bx - ax > 180 * k { bx -= 360 * k } else if ax - bx > 180 * k { bx += 360 * k }
        let by = b.latitude
        let dx = bx - ax, dy = by - ay
        let length = (dx * dx + dy * dy).squareRoot()
        guard length > 1e-6 else { return [CLLocationCoordinate2D(latitude: a.latitude, longitude: a.longitude)] }
        // Control point: midpoint pushed perpendicular to the segment.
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

    /// The whole trip as one smooth path of arcs between consecutive stops.
    @MainActor
    static func path(for trip: Trip) -> [CLLocationCoordinate2D] {
        cached(for: trip).path
    }

    /// Midpoint of each arc plus the on-screen direction (radians, 0 = east, clockwise), for arrows.
    @MainActor
    static func arrows(for trip: Trip) -> [(id: Int, coordinate: CLLocationCoordinate2D, angle: Double)] {
        cached(for: trip).arrows
    }

    @MainActor
    static func labels(for trip: Trip) -> [StopLabel] {
        cached(for: trip).stopLabels
    }

    private static func buildStopLabels(for trip: Trip) -> [StopLabel] {
        var order: [Int64] = []
        var firstStop: [Int64: TripStop] = [:]
        var numbers: [Int64: [Int]] = [:]
        for (i, stop) in trip.stops.enumerated() {
            if numbers[stop.placeID] == nil {
                order.append(stop.placeID)
                firstStop[stop.placeID] = stop
            }
            numbers[stop.placeID, default: []].append(i + 1)
        }
        return order.compactMap { id in
            guard let stop = firstStop[id], let nums = numbers[id] else { return nil }
            let shown = nums.prefix(3).map(String.init).joined(separator: " · ") + (nums.count > 3 ? "…" : "")
            return StopLabel(id: id, coordinate: CLLocationCoordinate2D(latitude: stop.coordinate.latitude,
                                                                       longitude: stop.coordinate.longitude),
                             text: shown, isStart: nums.first == 1)
        }
    }
}

/// Stop numbers for the focused trip, grouped by place (a revisited place shows "2 · 7").
struct StopLabel: Identifiable {
    let id: Int64
    let coordinate: CLLocationCoordinate2D
    let text: String
    let isStart: Bool
}

@MainActor
func stopLabels(for trip: Trip) -> [StopLabel] {
    RouteGeometry.labels(for: trip)
}

struct StopBadge: View {
    let text: String
    let isStart: Bool
    let color: Color

    var body: some View {
        HStack(spacing: 3) {
            if isStart { Image(systemName: "flag.fill").font(.system(size: 8, weight: .bold)) }
            Text(text).font(.system(size: 10, weight: .bold)).monospacedDigit()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color, in: Capsule())
        .overlay(Capsule().stroke(.white, lineWidth: 1.5))
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .offset(y: -18)
        .allowsHitTesting(false)
    }
}

struct RouteArrow: View {
    let angle: Double
    let color: Color

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .heavy))
            .foregroundStyle(color)
            .shadow(color: .white, radius: 0.5)
            .shadow(color: .white, radius: 1)
            .rotationEffect(.radians(angle))
            .allowsHitTesting(false)
    }
}

/// Card describing the focused trip. Its header holds the trip's name: click the pencil or
/// double-click the title to rename; Return saves, Esc cancels, an empty name removes it.
struct TripCard: View {
    @Environment(AppModel.self) private var model
    let trip: Trip
    let placeCount: Int
    let onClose: () -> Void
    let onFit: () -> Void
    var onPlay: (() -> Void)?

    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(TripStyle.color(trip)).frame(width: 4).frame(maxHeight: .infinity)
            if let cover = trip.coverPath {
                CoverImage(path: cover, pixels: 192)
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contextMenu { Button("Remove Cover Photo") { model.setTripCover(trip, path: nil) } }
            }
            VStack(alignment: .leading, spacing: 4) {
                header
                Text(subtitle)
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .lineLimit(1)
                NoteField(text: trip.note, placeholder: "Trip journal: add a note…",
                          hints: model.places.filter { trip.placeIDs.contains($0.id) }.flatMap { [$0.name, $0.country].compactMap { $0 } }) { note in
                    model.setTripNote(trip, note)
                }
                .id(trip.id)
                .font(.callout)
            }
            if let onPlay {
                Button(action: onPlay) { Image(systemName: "play.circle.fill").font(.title3) }
                    .buttonStyle(.borderless).foregroundStyle(TripStyle.color(trip)).help("Play trip")
            }
            Button(action: onFit) { Image(systemName: "scope") }
                .buttonStyle(.borderless).help("Zoom to this trip")
            Button(action: onClose) { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Show all trips")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 480, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .floatingPanel(RoundedRectangle(cornerRadius: 16, style: .continuous), shadow: 6)
        .onChange(of: trip.id) { _, _ in isEditing = false }
    }

    @ViewBuilder
    private var header: some View {
        if isEditing {
            HStack(spacing: 6) {
                TextField("Trip name", text: $draft, prompt: Text("Name this trip"))
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.weight(.semibold))
                    .frame(minWidth: 200)
                    .focused($fieldFocused)
                    .onSubmit(commit)
                    .onExitCommand { isEditing = false }
                Button("Save", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.small)
            }
        } else {
            HStack(spacing: 6) {
                Text(trip.name ?? "Untitled trip")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(trip.name == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .onTapGesture(count: 2, perform: startEditing)
                Button(action: startEditing) {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .help(trip.name == nil ? "Name this trip" : "Rename this trip")
            }
        }
    }

    private var subtitle: String {
        "\(trip.dateRangeTitle) · \(placeCount) places · \(Int(trip.distanceKm).formatted()) km · \(trip.mediaCount.formatted()) photos/videos"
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
