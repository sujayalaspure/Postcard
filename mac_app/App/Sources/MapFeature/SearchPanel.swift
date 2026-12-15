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
    @State private var groupedSections: [(kind: SearchResult.Kind, items: [(index: Int, result: SearchResult, info: SearchRowInfo)])] = []
    @State private var flatOrderedResults: [SearchResult] = []
    @State private var moments: [Moment] = []
    @State private var momentRows: [[MomentRowItem]] = []
    @State private var momentQuery: MomentQuery?
    @State private var momentsLoading = false
    @State private var momentTask: Task<Void, Never>?
    @State private var highlighted = 0
    @State private var keyboardNavigating = false
    @State private var keyMonitor: Any?
    @State private var mouseMonitor: Any?
    @FocusState private var focused: Bool

    private static let gridColumns = 4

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
        .onChange(of: query) { _, _ in
            keyboardNavigating = false
            refresh()
        }
        .onChange(of: model.momentPlayback == nil) { _, isClosed in
            if isClosed {
                Task { @MainActor in focused = true }
            }
        }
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
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(groupedSections, id: \.kind) { section in
                            sectionHeader(section.kind.rawValue.uppercased())
                            ForEach(section.items, id: \.index) { item in
                                SearchResultRow(info: item.info,
                                                isHighlighted: item.index == highlighted)
                                    .onTapGesture { model.open(item.result) }
                                    .onHover { hovering in
                                        if hovering && !keyboardNavigating {
                                            highlighted = item.index
                                        }
                                    }
                            }
                        }
                        if !moments.isEmpty {
                            sectionHeader("MOMENTS" + (momentQuery?.scope.map { " · \($0.uppercased())" } ?? ""))
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(Array(momentRows.enumerated()), id: \.offset) { _, rowItems in
                                    HStack(spacing: 8) {
                                        ForEach(rowItems, id: \.index) { item in
                                            MomentGridCard(moment: item.moment,
                                                           isHighlighted: item.index == highlighted)
                                                .onTapGesture {
                                                    highlighted = item.index
                                                    model.play(moments, at: item.offset)
                                                }
                                                .onHover { hovering in
                                                    if hovering && !keyboardNavigating {
                                                        highlighted = item.index
                                                    }
                                                }
                                        }
                                        if rowItems.count < Self.gridColumns {
                                            ForEach(0..<(Self.gridColumns - rowItems.count), id: \.self) { _ in
                                                Color.clear.frame(maxWidth: .infinity)
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.top, 4)
                        }
                    }
                    .padding(.bottom, 10)
                }
                .frame(maxHeight: 460)
                .onChange(of: highlighted) { _, index in
                    proxy.scrollTo(index, anchor: nil)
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
    }

    private struct MomentRowItem {
        let index: Int
        let offset: Int
        let moment: Moment
    }

    private func rebuildMomentRows() {
        let base = flatOrderedResults.count
        let items = moments.enumerated().map {
            MomentRowItem(index: base + $0.offset, offset: $0.offset, moment: $0.element)
        }
        momentRows = stride(from: 0, to: items.count, by: Self.gridColumns).map {
            Array(items[$0..<min($0 + Self.gridColumns, items.count)])
        }
    }

    // MARK: Data

    private func refresh() {
        let found = model.search(query)
        results = found
        var nextSections: [(kind: SearchResult.Kind, items: [(index: Int, result: SearchResult, info: SearchRowInfo)])] = []
        var nextFlat: [SearchResult] = []
        nextFlat.reserveCapacity(found.count)
        for kind in SearchResult.Kind.allCases {
            let ofKind = found.filter { $0.kind == kind }
            guard !ofKind.isEmpty else { continue }
            var items: [(index: Int, result: SearchResult, info: SearchRowInfo)] = []
            items.reserveCapacity(ofKind.count)
            for r in ofKind {
                items.append((nextFlat.count, r, describe(r)))
                nextFlat.append(r)
            }
            nextSections.append((kind, items))
        }
        groupedSections = nextSections
        flatOrderedResults = nextFlat
        highlighted = 0
        rebuildMomentRows()
        refreshMoments()
    }

    /// Visual search is slower than the text search (~50 ms plus a model call), so it runs
    /// after a short pause in typing and fills in below the other results.
    private func refreshMoments() {
        momentTask?.cancel()
        let text = query
        guard model.visualSearchStatus.isReady, text.trimmingCharacters(in: .whitespaces).count >= 3 else {
            moments = []; momentRows = []; momentQuery = nil; momentsLoading = false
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
            rebuildMomentRows()
            momentsLoading = false
        }
    }

    private func startKeyMonitor() {
        stopKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Ignore search shortcuts while the preview player sheet is open so Esc/←/→ control the player.
            guard model.showSearch, model.momentPlayback == nil else { return event }
            guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
                keyboardNavigating = false
                return event
            }
            switch event.keyCode {
            case 125: moveVertical(1); return nil                     // ↓
            case 126: moveVertical(-1); return nil                    // ↑
            case 123: return moveHorizontal(-1) ? nil : event         // ←
            case 124: return moveHorizontal(1) ? nil : event          // →
            case 36 where !focused, 76 where !focused: openHighlighted(); return nil // Return / Enter
            case 53: model.showSearch = false; return nil             // Esc
            default:
                keyboardNavigating = false
                return event
            }
        }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
            if keyboardNavigating { keyboardNavigating = false }
            return event
        }
    }

    private func stopKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        keyMonitor = nil
        mouseMonitor = nil
    }

    private func moveVertical(_ delta: Int) {
        let listCount = results.count
        let momentCount = moments.count
        let total = listCount + momentCount
        guard total > 0 else { return }
        keyboardNavigating = true

        if delta > 0 {
            if highlighted < listCount {
                highlighted = (highlighted + 1 < total) ? highlighted + 1 : 0
            } else {
                let offset = highlighted - listCount
                let next = offset + Self.gridColumns
                if next < momentCount {
                    highlighted = listCount + next
                } else if (offset / Self.gridColumns) < ((momentCount - 1) / Self.gridColumns) {
                    highlighted = listCount + momentCount - 1
                } else {
                    highlighted = 0
                }
            }
        } else {
            if highlighted == 0 {
                highlighted = total - 1
            } else if highlighted < listCount {
                highlighted -= 1
            } else {
                let offset = highlighted - listCount
                if offset >= Self.gridColumns {
                    highlighted = listCount + offset - Self.gridColumns
                } else if listCount > 0 {
                    highlighted = listCount - 1
                } else {
                    highlighted = total - 1
                }
            }
        }
    }

    private func moveHorizontal(_ delta: Int) -> Bool {
        let listCount = results.count
        let momentCount = moments.count
        let total = listCount + momentCount
        guard keyboardNavigating, momentCount > 0, highlighted >= listCount else { return false }
        if delta < 0 {
            highlighted = highlighted > listCount ? highlighted - 1 : (listCount > 0 ? listCount - 1 : total - 1)
        } else {
            highlighted = highlighted + 1 < total ? highlighted + 1 : 0
        }
        return true
    }

    private func openHighlighted() {
        guard model.momentPlayback == nil else { return }
        if highlighted >= flatOrderedResults.count {
            let offset = highlighted - flatOrderedResults.count
            if moments.indices.contains(offset) { model.play(moments, at: offset) }
            return
        }
        guard flatOrderedResults.indices.contains(highlighted) else { return }
        model.open(flatOrderedResults[highlighted])
    }

    private func describe(_ result: SearchResult) -> SearchRowInfo {
        switch result {
        case .place(let name, let country, let places):
            let media = places.reduce(0) { $0 + $1.mediaCount }
            let months = places.prefix(3).map { MonthFormat.short($0.month) }.joined(separator: ", ")
                + (places.count > 3 ? " +\(places.count - 3)" : "")
            return SearchRowInfo(icon: "mappin.circle.fill", tint: .red,
                                 title: [name, country].compactMap { $0 }.joined(separator: ", "),
                                 subtitle: "\(months) · \(media.formatted()) photos/videos")
        case .trip(let trip):
            return SearchRowInfo(icon: "suitcase.rolling.fill", tint: TripStyle.color(trip),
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
            return SearchRowInfo(icon: "calendar", tint: .orange, title: "Show \(title)",
                                 subtitle: "\(placeCount) places · \(media.formatted()) photos/videos · sets the filter")
        case .day(let day, let places):
            let names = places.compactMap(\.name)
            let title = day.dayKey.replacingOccurrences(of: "-", with: " ")
            return SearchRowInfo(icon: "calendar.day.timeline.left", tint: .orange,
                                 title: "Where you were on \(MonthFormat.day(day))",
                                 subtitle: places.isEmpty ? "No photos that day (\(title))"
                                     : names.isEmpty ? "\(places.count) places" : names.prefix(4).joined(separator: ", "))
        case .folder(let path, let ids, let media):
            return SearchRowInfo(icon: "folder.fill", tint: .blue, title: (path as NSString).lastPathComponent,
                                 subtitle: "\((path as NSString).deletingLastPathComponent) · \(ids.count) places · \(media.formatted()) items")
        }
    }
}

private struct SearchRowInfo {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
}

private struct SearchResultRow: View {
    let info: SearchRowInfo
    let isHighlighted: Bool

    var body: some View {
        HStack(spacing: 12) {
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
}

private struct MomentGridCard: View {
    let moment: Moment
    let isHighlighted: Bool

    private var subtitle: String {
        var details: [String] = []
        if let c = moment.captured { details.append(MonthFormat.day(c)) }
        if let p = moment.placeName { details.append(p) }
        if moment.timeSec != nil, moment.moments.count > 1 { details.append("\(moment.moments.count) moments") }
        else if !moment.tags.isEmpty { details.append(moment.tags.prefix(2).joined(separator: ", ")) }
        return details.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            MomentThumbnail(moment: moment, width: 130, height: 88)
                .overlay(alignment: .bottomLeading) {
                    if moment.isVideo {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(.black.opacity(0.6), in: Circle())
                            .padding(4)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(moment.fileName)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .lineLimit(1)
                        .foregroundStyle(isHighlighted ? .white.opacity(0.85) : .secondary)
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(isHighlighted ? .white : .primary)
        .background(isHighlighted ? Color.accentColor : Color.primary.opacity(0.04),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isHighlighted ? Color.accentColor : Color.primary.opacity(0.08),
                              lineWidth: isHighlighted ? 2 : 1)
        )
        .contentShape(Rectangle())
        .help(subtitle.isEmpty ? moment.fileName : "\(moment.fileName)\n\(subtitle)")
    }
}
