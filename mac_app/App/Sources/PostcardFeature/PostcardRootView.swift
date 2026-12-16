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

    @State private var mode: PostcardMode = .library
    @State private var mediaFilter: PostcardMediaFilter = .all
    @State private var searchQuery = ""
    @State private var detailRoute: PostcardDetailRoute?
    @State private var showDrivesPopover = false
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
        .onChange(of: model.showSearch) { _, show in
            if show {
                isSearchFocused = true
                model.showSearch = false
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
            .frame(width: 380)
        }
        .sheet(isPresented: $model.showFAQ) {
            FAQView(onDone: { model.showFAQ = false })
        }
        .sheet(item: $model.momentPlayback) { playback in
            MomentPlayerView(playback: playback).environment(model)
        }
        .alert(
            "Travel Location Extractor",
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
                if model.isScanning || model.visualIndexState != nil || model.namingState?.isRunning == true {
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
                }

                Text(drivesPillTitle)
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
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
            Button {
                withAnimation(.ui(reduceMotion, 0.16)) {
                    detailRoute = nil
                }
            } label: {
                Label("Back", systemImage: "chevron.left")
                    .labelStyle(.iconOnly)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(detailRoute == nil)
            .help(detailRoute == nil ? "Back" : "Back to \(detailRoute?.sourceTitle ?? "Library")")

            searchField

            Spacer(minLength: 8)

            modeSwitcher
            mediaFilterSwitcher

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

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(PostcardTheme.secondaryInk)
                .font(.callout)
            TextField("What are you searching for?", text: $searchQuery)
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .frame(minWidth: 200, idealWidth: 280, maxWidth: 360)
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
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(PostcardTheme.cardSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isSearchFocused ? PostcardTheme.activePillFill : PostcardTheme.hairlineBorder,
                    lineWidth: isSearchFocused ? 1.5 : 1
                )
        )
    }

    private var modeSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(PostcardMode.allCases) { item in
                let isSelected = mode == item
                Button {
                    withAnimation(.ui(reduceMotion, 0.16)) {
                        detailRoute = nil
                        mode = item
                    }
                } label: {
                    Label(item.label, systemImage: item.systemImage)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(isSelected ? PostcardTheme.activePillInk : PostcardTheme.primaryInk)
                        .background(
                            isSelected ? PostcardTheme.activePillFill : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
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

    private var mediaFilterSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(PostcardMediaFilter.allCases) { item in
                let isSelected = mediaFilter == item
                Button {
                    withAnimation(.ui(reduceMotion, 0.16)) { mediaFilter = item }
                } label: {
                    Text(item.label)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .foregroundStyle(isSelected ? PostcardTheme.activePillInk : PostcardTheme.secondaryInk)
                        .background(
                            isSelected ? PostcardTheme.activePillFill.opacity(0.85) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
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

    // MARK: - Workspace Body

    @ViewBuilder
    private var workspaceBody: some View {
        ZStack {
            Group {
                switch mode {
                case .library:
                    LibraryHomeView(
                        searchQuery: searchQuery,
                        mediaKind: mediaFilter.gridKindFilter,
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
                        externalSearchQuery: searchQuery
                    ) { mediaID, contextIDs, sourceTitle in
                        withAnimation(.ui(reduceMotion, 0.16)) {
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
                        withAnimation(.ui(reduceMotion, 0.16)) {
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
                        withAnimation(.ui(reduceMotion, 0.16)) {
                            detailRoute = nil
                            mode = .map
                        }
                        Task { @MainActor in
                            await Task.yield()
                            _ = model.showOnMap(detail: detail)
                        }
                    }
                )
                .background(PostcardTheme.canvasBackground)
            }
        }
    }

    private func openLibraryDetail(
        mediaID: Int64,
        contextIDs: [Int64],
        matchedMoments: [Double]
    ) {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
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
