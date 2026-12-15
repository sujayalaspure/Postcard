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
    @State private var showNewTrip = false
    @State private var pendingDeletion: Trip?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public var body: some View {
        let names = model.places.reduce(into: [Int64: String]()) { $0[$1.id] = $1.name }
        let entries = visibleTrips(names: names)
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
                .frame(maxHeight: .infinity)
            } else if entries.isEmpty {
                ContentUnavailableView.search(text: search)
                    .frame(maxHeight: .infinity)
            } else {
                List(selection: Binding(get: { model.selectedTripID },
                                        set: { id in model.focusTrip(model.trips.first { $0.id == id }) })) {
                    ForEach(entries, id: \.trip.id) { entry in
                        let trip = entry.trip
                        row(trip, route: entry.route)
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
                                if let folder = trip.folder {
                                    Button("Show Folder in Finder") {
                                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
                                    }
                                    Divider()
                                    Button("Delete Trip…", role: .destructive) { pendingDeletion = trip }
                                }
                            }
                    }
                }
                .listStyle(.inset)
                .animation(.ui(reduceMotion), value: entries.count)
            }
        }
        .frame(minWidth: 300)
        .sheet(isPresented: $showNewTrip) { NewTripSheet() }
        .confirmationDialog("Delete \u{201C}\(pendingDeletion?.displayTitle ?? "")\u{201D}?",
                            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                            presenting: pendingDeletion) { trip in
            Button("Delete Trip", role: .destructive) { model.deleteTrip(trip) }
        } message: { _ in
            Text("The trip, its note and cover are removed. Your photos are not touched.")
        }
    }

    // MARK: Pieces

    private func header(total: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Trips", systemImage: "suitcase.rolling")
                    .font(.headline)
                Text("\(total)")
                    .font(.caption.weight(.semibold)).monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.ui(reduceMotion), value: total)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                Spacer()
                Button {
                    showNewTrip = true
                } label: {
                    Image(systemName: "plus")
                }
                .controlSize(.small)
                .help("New trip from a folder of photos")
                .disabled(model.isScanning)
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
    private func row(_ trip: Trip, route: String) -> some View {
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
                if trip.folder != nil && trip.stops.isEmpty {
                    Text("No located photos in this folder for these dates")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("\(places) places · \(Int(trip.distanceKm).formatted()) km · \(trip.mediaCount.formatted()) photos/videos")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        .lineLimit(1)
                }
                if let folder = trip.folder {
                    Label((folder as NSString).lastPathComponent, systemImage: "folder")
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(route)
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

    private func visibleTrips(names: [Int64: String]) -> [(trip: Trip, route: String)] {
        let all = model.trips.reversed()     // newest first
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else {
            return all.map { ($0, routeSummary($0, names: names)) }
        }
        return all.compactMap { trip in
            let route = routeSummary(trip, names: names)
            if trip.name?.lowercased().contains(query) == true
                || trip.dateRangeTitle.lowercased().contains(query)
                || trip.note?.lowercased().contains(query) == true
                || route.lowercased().contains(query) {
                return (trip, route)
            }
            return nil
        }
    }

    /// "Amravati → Wardha → … → Guwahati" from the trip's named places (`names`: place id → name,
    /// built once per update rather than once per row).
    private func routeSummary(_ trip: Trip, names: [Int64: String]) -> String {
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

/// Name, dates and photo folder for a trip the user creates by hand.
struct NewTripSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var start = Date()
    @State private var end = Date()
    @State private var folder: URL?

    var body: some View {
        Form {
            TextField("Name", text: $name, prompt: Text("Goa with friends"))
            DatePicker("Start", selection: $start, displayedComponents: .date)
            DatePicker("End", selection: $end, in: start..., displayedComponents: .date)
            LabeledContent("Photos") {
                HStack {
                    Text(folder?.lastPathComponent ?? "No folder chosen")
                        .foregroundStyle(folder == nil ? .secondary : .primary)
                        .lineLimit(1).truncationMode(.middle)
                    Button("Choose…", action: chooseFolder)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .navigationTitle("New Trip")
        .onChange(of: start) { _, new in if end < new { end = new } }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") {
                    if let folder { model.createTrip(name: name, from: start, to: end, folder: folder) }
                    dismiss()
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || folder == nil)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder with this trip's photos and videos"
        if panel.runModal() == .OK { folder = panel.url }
    }
}

/// Public wrapper so the panel can use the same trip colours as the map.
enum TripStyleColor {
    static func color(_ trip: Trip) -> Color { TripStyle.color(trip) }
}
