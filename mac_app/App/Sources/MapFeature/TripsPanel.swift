// Trips panel shown in the right-hand inspector: every trip in the current filter, newest
// first. Click a trip to focus it on the map; double-click its name (or use the context
// menu) to rename it.

import AppCore
import SwiftUI
import TLEModels

public struct TripsPanel: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var editingTripID: String?
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    public init() {}

    public var body: some View {
        let trips = visibleTrips
        VStack(spacing: 0) {
            header(total: model.trips.count)
            Divider()
            if model.trips.isEmpty {
                ContentUnavailableView(
                    "No Trips",
                    systemImage: "suitcase.rolling",
                    description: Text(model.filter.isActive
                        ? "No trips in the current year/month filter."
                        : "Trips appear when photos at two or more places are taken within 36 hours of each other.")
                )
            } else if trips.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                List(selection: Binding(get: { model.selectedTripID },
                                        set: { id in model.focusTrip(model.trips.first { $0.id == id }) })) {
                    ForEach(trips) { trip in
                        row(trip)
                            .tag(trip.id)
                            .contextMenu {
                                Button("Rename…") { startEditing(trip) }
                                if trip.name != nil {
                                    Button("Remove Name") { model.renameTrip(trip, to: "") }
                                }
                                if trip.coverPath != nil {
                                    Button("Remove Cover Photo") { model.setTripCover(trip, path: nil) }
                                }
                                Divider()
                                Button("Show on Map") { model.focusTrip(trip) }
                                Button("Play Trip", systemImage: "play.fill") { PlaybackRequests.shared.play(trip) }
                            }
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(minWidth: 300)
    }

    // MARK: Pieces

    private func header(total: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Trips", systemImage: "suitcase.rolling")
                    .font(.headline)
                Text("\(total)")
                    .font(.caption.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                Spacer()
                if model.selectedTripID != nil {
                    Button("Show All") { model.focusTrip(nil) }
                        .controlSize(.small)
                }
                Button {
                    model.showTripsPanel = false
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Close")
            }
            TextField("Search trips", text: $search, prompt: Text("Search by name, place or month"))
                .textFieldStyle(.roundedBorder)
        }
        .padding(12)
    }

    @ViewBuilder
    private func row(_ trip: Trip) -> some View {
        let places = trip.placeIDs.count
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(TripStyleColor.color(trip))
                .frame(width: 4)
                .frame(maxHeight: .infinity)
            if let cover = trip.coverPath {
                CoverImage(path: cover, pixels: 192)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 3) {
                if editingTripID == trip.id {
                    TextField("Trip name", text: $draft, prompt: Text("Name this trip"))
                        .textFieldStyle(.roundedBorder)
                        .focused($fieldFocused)
                        .onSubmit { commit(trip) }
                        .onExitCommand { editingTripID = nil }
                } else {
                    Text(trip.name ?? "Untitled trip")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(trip.name == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .onTapGesture(count: 2) { startEditing(trip) }
                }
                Text(trip.dateRangeTitle)
                    .font(.callout)
                Text("\(places) places · \(Int(trip.distanceKm).formatted()) km · \(trip.mediaCount.formatted()) photos/videos")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .lineLimit(1)
                Text(routeSummary(trip))
                    .font(.caption2).foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let note = trip.note {
                    Label(note, systemImage: "text.quote")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: Data

    private var visibleTrips: [Trip] {
        let all = Array(model.trips.reversed())     // newest first
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return all }
        return all.filter { trip in
            if trip.name?.lowercased().contains(query) == true { return true }
            if trip.dateRangeTitle.lowercased().contains(query) { return true }
            if trip.note?.lowercased().contains(query) == true { return true }
            return routeSummary(trip).lowercased().contains(query)
        }
    }

    /// "Amravati → Wardha → … → Guwahati" from the trip's named places.
    private func routeSummary(_ trip: Trip) -> String {
        let names = model.places.reduce(into: [Int64: String]()) { $0[$1.id] = $1.name }
        var seen = Set<String>()
        let ordered = trip.stops.compactMap { names[$0.placeID] ?? nil }.filter { seen.insert($0).inserted }
        guard let first = ordered.first else { return "" }
        if ordered.count <= 4 { return ordered.joined(separator: " → ") }
        return "\(first) → \(ordered[1]) → … → \(ordered.last!)"
    }

    private func startEditing(_ trip: Trip) {
        draft = trip.name ?? ""
        editingTripID = trip.id
        DispatchQueue.main.async { fieldFocused = true }
    }

    private func commit(_ trip: Trip) {
        model.renameTrip(trip, to: draft)
        editingTripID = nil
    }
}

/// Public wrapper so the panel can use the same trip colours as the map.
enum TripStyleColor {
    static func color(_ trip: Trip) -> Color { TripStyle.color(trip) }
}
