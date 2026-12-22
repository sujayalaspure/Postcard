import AppCore
import AppKit
import LibraryFeature
import MapFeature
import MomentsFeature
import RecapFeature
import SwiftUI
import TLEModels

public enum PostcardMode: String, CaseIterable, Identifiable, Sendable {
    case library
    case map
    case trips

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .library: "Library"
        case .map: "Map"
        case .trips: "Trips"
        }
    }

    public var systemImage: String {
        switch self {
        case .library: "photo.on.rectangle.angled"
        case .map: "map"
        case .trips: "point.topleft.down.to.point.bottomright.curvepath"
        }
    }
}

public enum PostcardMediaFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case photos
    case videos

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: "All"
        case .photos: "Photos"
        case .videos: "Videos"
        }
    }

    public var gridKindFilter: MediaKindFilter {
        switch self {
        case .all: .all
        case .photos: .photos
        case .videos: .videos
        }
    }
}

/// Route state for Screen 2 (Clip & Photo Detail).
public struct PostcardDetailRoute: Equatable, Sendable {
    public var mediaID: Int64
    public var contextIDs: [Int64]
    public var sourceTitle: String
    public var matchedMoments: [Double]

    public init(
        mediaID: Int64,
        contextIDs: [Int64],
        sourceTitle: String,
        matchedMoments: [Double] = []
    ) {
        self.mediaID = mediaID
        self.contextIDs = contextIDs
        self.sourceTitle = sourceTitle
        self.matchedMoments = matchedMoments
    }
}

/// Full-bleed Postcard V2 workspace shell with compact top bar, mode switcher,
/// shared sheets, and Screen 1-5 panels.
public struct PostcardRootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var modePillNamespace

    @State private var mode: PostcardMode = .library
    @State private var mediaFilter: PostcardMediaFilter = .all
    @State private var searchQuery = ""
    @State private var searchHints: [String] = []
    @State private var searchHintIndex = 0
    /// `searchQuery` after 120 ms of no typing; clearing applies immediately.
    @State private var committedQuery = ""
    @State private var detailRoute: PostcardDetailRoute?
    @State private var showDrivesPopover = false
    @State private var slashKeyMonitor: Any?
    @FocusState private var isSearchFocused: Bool

    public init() {}

    public var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            topBar
            Divider().overlay(PostcardTheme.hairlineBorder)
            workspaceBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 0)
        }
        .background(PostcardTheme.canvasBackground)
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            guard !folders.isEmpty, !model.isScanning else { return false }
            model.addFolders(folders)
            return true
        }
        .task(id: searchQuery) {
            if !searchQuery.isEmpty {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
            }
            committedQuery = searchQuery
        }
        .onChange(of: model.showSearch) { _, show in
            if show {
                isSearchFocused = true
                model.showSearch = false
            }
        }
        .onAppear {
            guard slashKeyMonitor == nil else { return }
            slashKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                guard event.charactersIgnoringModifiers == "/",
                      mods.isDisjoint(with: [.command, .control, .option]) else {
                    return event
                }
                if let responder = NSApp.keyWindow?.firstResponder,
                   responder is NSText || responder is NSTextField {
                    return event
                }
                isSearchFocused = true
                return nil
            }
        }
        .onDisappear {
            if let monitor = slashKeyMonitor {
                NSEvent.removeMonitor(monitor)
                slashKeyMonitor = nil
            }
        }
        .sheet(isPresented: $model.showStats) {
            StatsView().environment(model)
        }
        .sheet(isPresented: $model.showRecapPoster) {
            RecapPosterView().environment(model)
        }
        .sheet(isPresented: $model.showAbout) {
            AboutView(
                onShowFAQ: { model.showAbout = false; model.showFAQ = true },
                onDone: { model.showAbout = false }
            )
            .frame(width: 500)
        }
        .sheet(isPresented: $model.showFAQ) {
            FAQView(onDone: { model.showFAQ = false })
        }
        .sheet(item: $model.momentPlayback) { playback in
            MomentPlayerView(playback: playback).environment(model)
        }
        .alert(
            "Postcard",
            isPresented: Binding(
                get: { model.alertMessage != nil },
                set: { if !$0 { model.alertMessage = nil } }
            )
        ) {
            Button("OK") { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
    }

    private var drivesAndIndexPill: some View {
        Button {
            showDrivesPopover.toggle()
        } label: {
            HStack(spacing: 6) {
                if model.isScanning || model.visualIndexState != nil || model.postcardPipelineState != nil || model.namingState?.isRunning == true {
                    ProgressView()
                        .controlSize(.mini)
                } else if model.scanState?.error != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if model.folders.isEmpty {
                    Image(systemName: "folder.badge.plus")
                        .font(.caption)
                        .foregroundStyle(PostcardTheme.routeAccent)
                } else {
                    let hasOffline = model.folders.contains { !$0.isOnline }
                    Circle()
                        .fill(hasOffline ? PostcardTheme.inferredAccent : Color.green)
                        .frame(width: 7, height: 7)
                        .transition(.scale.combined(with: .opacity))
                }

                Text(drivesPillTitle)
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(PostcardTheme.primaryInk)
            .background(PostcardTheme.secondarySurface, in: Capsule())
            .overlay(Capsule().strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Drives, indexing progress, and camera clock offsets")
        .popover(isPresented: $showDrivesPopover, arrowEdge: .bottom) {
            DrivesIndexingPopover()
                .environment(model)
        }
    }

    private var drivesPillTitle: String {
        if model.isScanning, let p = model.scanState?.progress {
            if p.filesTotal > 0 && p.phase == .reading {
                return "Scanning \(p.filesDone.formatted())/\(p.filesTotal.formatted())"
            }
            return "Scanning…"
        }
        if let idx = model.visualIndexState {
            return "Indexing \(idx.done.formatted())/\(idx.total.formatted())"
        }
        if let pipe = model.postcardPipelineState {
            let label = pipe.stage == .audio ? "Audio" : "Story"
            return "\(label) \(pipe.done.formatted())/\(pipe.total.formatted())"
        }
        if let naming = model.namingState, naming.isRunning {
            return naming.total > 0 ? "Naming \(naming.named)/\(naming.total)" : "Naming…"
        }
        if model.scanState?.error != nil {
            return "Scan error"
        }
        if model.folders.isEmpty {
            return "Add Folder"
        }
        let offlineCount = model.folders.filter { !$0.isOnline }.count
        if offlineCount > 0 {
            return "\(offlineCount) offline"
        }
        return "Drives & Index"
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            searchField

            modeSwitcher
            tripsButton

            drivesAndIndexPill

            SettingsLink {
                Image(systemName: "gearshape")
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Settings (⌘,)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(PostcardTheme.topBarBackground)
    }

    private var searchPlaceholder: String {
        guard !searchHints.isEmpty else { return "What are you searching for?" }
        return "Try \u{201C}\(searchHints[searchHintIndex % searchHints.count])\u{201D}"
    }

    /// Rotates the placeholder through hints built from the library every 5 s; retries the load while the library is still empty.
    private func rotateSearchHints() async {
        while !Task.isCancelled {
            if searchHints.isEmpty { searchHints = await model.loadSearchHints() }
            try? await Task.sleep(for: .seconds(5))
            if searchQuery.isEmpty { withAnimation(.easeInOut(duration: 0.45)) { searchHintIndex += 1 } }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(PostcardTheme.secondaryInk)
                .font(.title3)
            // Own placeholder overlay: a TextField prompt can't animate between hints.
            TextField("", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.title2)
                .focused($isSearchFocused)
                .accessibilityLabel(searchPlaceholder)
                .background(alignment: .leading) {
                    if searchQuery.isEmpty {
                        Text(searchPlaceholder)
                            .font(.title2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .id(searchPlaceholder)
                            .transition(reduceMotion ? .opacity : .asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity),
                                removal: .move(edge: .top).combined(with: .opacity)
                            ))
                            .allowsHitTesting(false)
                    }
                }
                .clipped()
                .frame(minWidth: 280, idealWidth: 460, maxWidth: .infinity)
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(PostcardTheme.secondaryInk)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(PostcardTheme.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSearchFocused ? PostcardTheme.activePillFill : PostcardTheme.hairlineBorder,
                    lineWidth: isSearchFocused ? 1.5 : 1
                )
        )
        .task { await rotateSearchHints() }
    }

    private var modeSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(PostcardMode.allCases.filter { $0 != .trips }) { item in
                let isSelected = mode == item
                Button {
                    withAnimation(PostcardMotion.control(reduceMotion)) {
                        detailRoute = nil
                        mode = item
                    }
                } label: {
                    Label(item.label, systemImage: item.systemImage)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(isSelected ? PostcardTheme.activePillInk : PostcardTheme.primaryInk)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(PostcardTheme.activePillFill)
                                    .matchedGeometryEffect(id: "mode-pill", in: modePillNamespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(PostcardTheme.secondarySurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1)
        )
    }

    private var tripsButton: some View {
        Button {
            withAnimation(PostcardMotion.control(reduceMotion)) {
                detailRoute = nil
                mode = mode == .trips ? .library : .trips
            }
        } label: {
            Image(systemName: PostcardMode.trips.systemImage)
                .frame(width: 26, height: 26)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(mode == .trips ? PostcardTheme.activePillFill : nil)
        .help("Trips")
    }

    // MARK: - Workspace Body

    @ViewBuilder
    private var workspaceBody: some View {
        ZStack {
            Group {
                switch mode {
                case .library:
                    LibraryHomeView(
                        searchQuery: committedQuery,
                        mediaFilter: $mediaFilter,
                        onOpenDetail: { mediaID, contextIDs in
                            openLibraryDetail(mediaID: mediaID, contextIDs: contextIDs, matchedMoments: [])
                        },
                        onOpenDetailWithMoments: { mediaID, contextIDs, matchedMoments in
                            openLibraryDetail(mediaID: mediaID, contextIDs: contextIDs, matchedMoments: matchedMoments)
                        }
                    )
                case .map, .trips:
                    PostcardTripsView(
                        mode: mode == .trips ? .trips : .map,
                        mediaKind: mediaFilter.gridKindFilter,
                        externalSearchQuery: committedQuery
                    ) { mediaID, contextIDs, sourceTitle in
                        withAnimation(PostcardMotion.detail(reduceMotion)) {
                            detailRoute = PostcardDetailRoute(
                                mediaID: mediaID,
                                contextIDs: contextIDs,
                                sourceTitle: sourceTitle
                            )
                        }
                    }
                }
            }
            .opacity(detailRoute == nil ? 1 : 0)
            .scaleEffect(detailRoute == nil || reduceMotion ? 1 : 0.992)
            .allowsHitTesting(detailRoute == nil)

            if let route = detailRoute {
                ClipDetailView(
                    route: Binding(
                        get: { detailRoute ?? route },
                        set: { next in
                            if detailRoute != nil {
                                detailRoute = next
                            }
                        }
                    ),
                    onBack: {
                        withAnimation(PostcardMotion.detail(reduceMotion)) {
                            detailRoute = nil
                        }
                    },
                    onShowOnMap: { detail in
                        guard detail.effectiveCoordinate != nil || detail.placeID != nil else {
                            _ = model.showOnMap(detail: detail)
                            return
                        }
                        if let pid = detail.placeID, model.selectedPlaceID == pid {
                            model.selectedPlaceID = nil
                        }
                        withAnimation(PostcardMotion.detail(reduceMotion)) {
                            detailRoute = nil
                            mode = .map
                        }
                        _ = model.showOnMap(detail: detail)
                    }
                )
                .background(PostcardTheme.canvasBackground)
                .transition(PostcardMotion.detailTransition(reduceMotion))
            }
        }
    }

    private func openLibraryDetail(
        mediaID: Int64,
        contextIDs: [Int64],
        matchedMoments: [Double]
    ) {
        let trimmed = committedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = trimmed.isEmpty ? "Library" : "Search"
        withAnimation(.ui(reduceMotion, 0.16)) {
            detailRoute = PostcardDetailRoute(
                mediaID: mediaID,
                contextIDs: contextIDs,
                sourceTitle: source,
                matchedMoments: matchedMoments
            )
        }
    }
}
