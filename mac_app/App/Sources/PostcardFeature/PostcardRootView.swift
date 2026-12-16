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

/// Route state for Screen 2 (Clip & Photo Detail) ready for Slice 3.
public struct PostcardDetailRoute: Equatable, Sendable {
    public var mediaID: Int64
    public var contextIDs: [Int64]
    public var sourceTitle: String

    public init(mediaID: Int64, contextIDs: [Int64], sourceTitle: String) {
        self.mediaID = mediaID
        self.contextIDs = contextIDs
        self.sourceTitle = sourceTitle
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
    @FocusState private var isSearchFocused: Bool

    public init() {}

    public var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            topBar
            Divider().overlay(PostcardTheme.hairlineBorder)
            workspaceBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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

            ScanStatusView()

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
                        mediaKind: mediaFilter.gridKindFilter
                    ) { mediaID, contextIDs in
                        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                        let source = trimmed.isEmpty ? "Library" : "Search"
                        withAnimation(.ui(reduceMotion, 0.16)) {
                            detailRoute = PostcardDetailRoute(
                                mediaID: mediaID,
                                contextIDs: contextIDs,
                                sourceTitle: source
                            )
                        }
                    }
                case .map:
                    PostcardPlaceholderPanel(
                        icon: "map",
                        accent: PostcardTheme.routeAccent,
                        title: "Postcard Map",
                        subtitle: "High-FPS clustered map and synced media drawer arrive in Slice 5.",
                        details: [
                            "\(model.filteredPlaces.count.formatted()) places in current filter",
                            "\(model.places.count.formatted()) total places"
                        ]
                    ) {
                        HStack(spacing: 10) {
                            Button("Year Stats") { model.showStats = true }
                                .buttonStyle(.bordered)
                            Button("Year Recap") { model.showRecapPoster = true }
                                .buttonStyle(.bordered)
                        }
                    }
                case .trips:
                    PostcardPlaceholderPanel(
                        icon: "point.topleft.down.to.point.bottomright.curvepath",
                        accent: PostcardTheme.favoriteAccent,
                        title: "Trips & Place Pages",
                        subtitle: "Day-colored routes, trip playback, and cross-year Place Pages arrive in Slice 5.",
                        details: [
                            "\(model.trips.count.formatted()) trips loaded",
                            "\(model.availableYears.count.formatted()) years in library"
                        ]
                    ) {
                        HStack(spacing: 10) {
                            Button("Year Stats") { model.showStats = true }
                                .buttonStyle(.bordered)
                            Button("Year Recap") { model.showRecapPoster = true }
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
            .opacity(detailRoute == nil ? 1 : 0)
            .allowsHitTesting(detailRoute == nil)

            if let route = detailRoute {
                detailPlaceholderPanel(route)
                    .background(PostcardTheme.canvasBackground)
            }
        }
    }

    private func detailPlaceholderPanel(_ route: PostcardDetailRoute) -> some View {
        let index = route.contextIDs.firstIndex(of: route.mediaID).map { $0 + 1 }
        let breadcrumb = index.map { "\(route.sourceTitle) · \($0) of \(route.contextIDs.count)" } ?? route.sourceTitle
        return PostcardPlaceholderPanel(
            icon: "photo.artframe",
            accent: PostcardTheme.activePillFill,
            title: "Clip & Photo Detail",
            subtitle: "Inline player, matched-moment ticks, related strips, and inspector arrive in Slice 3.",
            details: [
                breadcrumb,
                "Media ID #\(route.mediaID)"
            ]
        ) {
            Button {
                withAnimation(.ui(reduceMotion, 0.16)) { detailRoute = nil }
            } label: {
                Label("Back to \(route.sourceTitle)", systemImage: "chevron.left")
            }
            .buttonStyle(.borderedProminent)
            .tint(PostcardTheme.routeAccent)
        }
    }
}

private struct PostcardPlaceholderPanel<Actions: View>: View {
    let icon: String
    let accent: Color
    let title: String
    let subtitle: String
    let details: [String]
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(PostcardTheme.mutedPillFill)
                    .frame(width: 68, height: 68)
                Image(systemName: icon)
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(accent)
            }

            VStack(spacing: 6) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(PostcardTheme.primaryInk)
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }

            if !details.isEmpty {
                HStack(spacing: 8) {
                    ForEach(details, id: \.self) { badge in
                        Text(badge)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(PostcardTheme.primaryInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(PostcardTheme.secondarySurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1))
                    }
                }
            }

            actions()
                .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: 580)
        .background(PostcardTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.06), radius: 14, y: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
