// Spotlight-style global search over the map (⌘F): places, trips, dates, folders, and
// "Moments": what is *in* photos and videos ("me standing on a road", "beach in Gokarna").
// ↑/↓ move, Return opens, Esc closes.

import AppCore
import AppKit
import MomentsFeature
import SwiftUI
import TLEModels

public struct SearchPanel: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var moments: [Moment] = []
    @State private var momentQuery: MomentQuery?
    @State private var momentsLoading = false
    @State private var momentTask: Task<Void, Never>?
    @State private var highlighted = 0
    @State private var keyMonitor: Any?
    @FocusState private var focused: Bool

    public init() {}

    public var body: some View {
        ZStack(alignment: .top) {
            // Click outside to close.
            Color.black.opacity(0.12)
                .ignoresSafeArea()
                .onTapGesture { model.showSearch = false }

            VStack(spacing: 0) {
                field
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Divider()
                    resultsList
                }
            }
            .frame(width: 600)
            // Material alone takes on the map's colours (a dark map made the light-mode panel look
            // dark, so text meant for a light panel had no contrast). The window colour on top keeps
            // a hint of blur but makes the panel match the system appearance over any map.
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.88))
            }
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
            .padding(.top, 70)
        }
        .task {
            focused = true
            await model.loadFolderIndex()
            refresh()
        }
        .onChange(of: query) { _, _ in refresh() }
        // The focused text field's editor eats ↑/↓ (it moves the cursor) before SwiftUI's
        // onKeyPress sees them, so arrows and Esc are taken from a local key monitor instead.
        .onAppear { startKeyMonitor() }
        .onDisappear { stopKeyMonitor() }
    }

    // MARK: Pieces

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.title2)
                .foregroundStyle(.secondary)
            // macOS ignores styling on a TextField's prompt and draws its own vibrant placeholder,
            // which blends with the map behind the panel and becomes unreadable. So the field has
            // no prompt and the placeholder is a plain Text drawn behind it.
            TextField("Search", text: $query, prompt: Text(""))
                .textFieldStyle(.plain)
                .font(.title2)
                .focused($focused)
                .onSubmit(openHighlighted)
                .background(alignment: .leading) {
                    if query.isEmpty {
                        Text(model.visualSearchStatus.isReady
                             ? "Places, dates, or what's in a photo: “me on a road”…"
                             : "Places, trips, dates (Dec 2024), folders…")
                            .font(.title2)
                            .foregroundStyle(Color.primary.opacity(0.45))
                            .lineLimit(1)
                            .allowsHitTesting(false)
                    }
                }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var resultsList: some View {
        if results.isEmpty && moments.isEmpty {
            HStack(spacing: 8) {
                if momentsLoading { ProgressView().controlSize(.small) }
                Text(momentsLoading ? "Looking inside photos and videos…" : "No matches for “\(query)”")
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                        ForEach(SearchResult.Kind.allCases, id: \.self) { kind in
                            let items = indexed.filter { $0.result.kind == kind }
                            if !items.isEmpty {
                                Section {
                                    ForEach(items, id: \.result.id) { item in
                                        row(item.result, isHighlighted: item.index == highlighted)
                                            .id(item.index)
                                            .onTapGesture { model.open(item.result) }
                                            .onHover { if $0 { highlighted = item.index } }
                                    }
                                } header: {
                                    sectionHeader(kind.rawValue.uppercased())
                                }
                            }
                        }
                        if !moments.isEmpty {
                            Section {
                                ForEach(Array(moments.enumerated()), id: \.element.id) { offset, moment in
                                    let index = results.count + offset
                                    momentRow(moment, isHighlighted: index == highlighted)
                                        .id(index)
                                        .onTapGesture { model.play(moments, at: offset) }
                                        .onHover { if $0 { highlighted = index } }
                                }
                            } header: {
                                sectionHeader("MOMENTS" + (momentQuery?.scope.map { " · \($0.uppercased())" } ?? ""))
                            }
                        }
                    }
                    .padding(.bottom, 8)
                }
                .frame(maxHeight: 420)
                .onChange(of: highlighted) { _, index in
                    withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(index) }
                }
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial)
    }

    private func momentRow(_ m: Moment, isHighlighted: Bool) -> some View {
        var details: [String] = []
        if let c = m.captured { details.append(MonthFormat.day(c)) }
        if let p = m.placeName { details.append(p) }
        if let t = m.timeSec, m.moments.count > 1 { details.append("\(m.moments.count) moments from \(Moment.clock(t))") }
        else if !m.tags.isEmpty { details.append(m.tags.prefix(3).joined(separator: ", ")) }
        return HStack(spacing: 12) {
            MomentThumbnail(moment: m)
            VStack(alignment: .leading, spacing: 1) {
                Text(m.fileName).font(.body.weight(.medium)).lineLimit(1)
                Text(details.joined(separator: " · ")).font(.caption).lineLimit(1)
                    .foregroundStyle(isHighlighted ? .white.opacity(0.85) : .secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: m.isVideo ? "play.circle.fill" : "photo")
                .foregroundStyle(isHighlighted ? .white.opacity(0.85) : .secondary)
        }
        .foregroundStyle(isHighlighted ? .white : .primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(isHighlighted ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }

    private func row(_ result: SearchResult, isHighlighted: Bool) -> some View {
        let info = describe(result)
        return HStack(spacing: 12) {
            Image(systemName: info.icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(isHighlighted ? .white : info.tint)
                .frame(width: 28, height: 28)
                .background((isHighlighted ? Color.white.opacity(0.2) : info.tint.opacity(0.15)),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(info.title).font(.body.weight(.medium)).lineLimit(1)
                Text(info.subtitle).font(.caption).lineLimit(1)
                    .foregroundStyle(isHighlighted ? .white.opacity(0.85) : .secondary)
            }
            Spacer(minLength: 0)
            if isHighlighted {
                Image(systemName: "return").font(.caption).foregroundStyle(.white.opacity(0.8))
            }
        }
        .foregroundStyle(isHighlighted ? .white : .primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isHighlighted ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }

    // MARK: Data

    /// Results in display order (grouped by kind) with their flat index for keyboard navigation.
    private var indexed: [(index: Int, result: SearchResult)] {
        let ordered = SearchResult.Kind.allCases.flatMap { kind in results.filter { $0.kind == kind } }
        return ordered.enumerated().map { ($0.offset, $0.element) }
    }

    private func refresh() {
        results = model.search(query)
        highlighted = 0
        refreshMoments()
    }

    /// Visual search is slower than the text search (~50 ms plus a model call), so it runs
    /// after a short pause in typing and fills in below the other results.
    private func refreshMoments() {
        momentTask?.cancel()
        let text = query
        guard model.visualSearchStatus.isReady, text.trimmingCharacters(in: .whitespaces).count >= 3 else {
            moments = []; momentQuery = nil; momentsLoading = false
            return
        }
        momentsLoading = true
        momentTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let found = await model.searchMoments(text)
            guard !Task.isCancelled, text == query else { return }
            moments = found.moments
            momentQuery = found.query
            momentsLoading = false
        }
    }

    private func startKeyMonitor() {
        stopKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return event }
            switch event.keyCode {
            case 125: move(1); return nil                        // ↓
            case 126: move(-1); return nil                       // ↑
            case 53: model.showSearch = false; return nil        // Esc
            default: return event
            }
        }
    }

    private func stopKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func move(_ delta: Int) {
        let count = results.count + moments.count
        guard count > 0 else { return }
        highlighted = (highlighted + delta + count) % count
    }

    private func openHighlighted() {
        if highlighted >= results.count {
            model.play(moments, at: highlighted - results.count)
            return
        }
        guard let item = indexed.first(where: { $0.index == highlighted }) else { return }
        model.open(item.result)
    }

    private struct RowInfo { var icon: String; var tint: Color; var title: String; var subtitle: String }

    private func describe(_ result: SearchResult) -> RowInfo {
        switch result {
        case .place(let name, let country, let places):
            let media = places.reduce(0) { $0 + $1.mediaCount }
            let months = places.prefix(3).map { MonthFormat.short($0.month) }.joined(separator: ", ")
                + (places.count > 3 ? " +\(places.count - 3)" : "")
            return RowInfo(icon: "mappin.circle.fill", tint: .red,
                           title: [name, country].compactMap { $0 }.joined(separator: ", "),
                           subtitle: "\(months) · \(media.formatted()) photos/videos")
        case .trip(let trip):
            return RowInfo(icon: "suitcase.rolling.fill", tint: TripStyle.color(trip),
                           title: trip.name ?? trip.dateRangeTitle,
                           subtitle: (trip.name != nil ? "\(trip.dateRangeTitle) · " : "")
                               + "\(trip.placeIDs.count) places · \(Int(trip.distanceKm).formatted()) km")
        case .month(let year, let month, let placeCount, let media):
            let title: String
            switch (year, month) {
            case let (y?, m?): title = MonthFormat.long(String(format: "%04d-%02d", y, m))
            case let (y?, nil): title = "All of \(y)"
            case let (nil, m?): title = "\(MonthFormat.longNames[m - 1]) (every year)"
            default: title = ""
            }
            return RowInfo(icon: "calendar", tint: .orange, title: "Show \(title)",
                           subtitle: "\(placeCount) places · \(media.formatted()) photos/videos · sets the filter")
        case .day(let day, let places):
            let names = places.compactMap(\.name)
            let title = day.dayKey.replacingOccurrences(of: "-", with: " ")
            return RowInfo(icon: "calendar.day.timeline.left", tint: .orange,
                           title: "Where you were on \(MonthFormat.day(day))",
                           subtitle: places.isEmpty ? "No photos that day (\(title))"
                               : names.isEmpty ? "\(places.count) places" : names.prefix(4).joined(separator: ", "))
        case .folder(let path, let ids, let media):
            return RowInfo(icon: "folder.fill", tint: .blue, title: (path as NSString).lastPathComponent,
                           subtitle: "\((path as NSString).deletingLastPathComponent) · \(ids.count) places · \(media.formatted()) items")
        }
    }
}
