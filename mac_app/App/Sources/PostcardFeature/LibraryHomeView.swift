import AppCore
import MapFeature
import SwiftUI
import TLEModels

/// Screen 1: Search and Library Home with controls row, virtualized `NSCollectionView` grid,
/// `Year / Month` popover, Quick Look on `Tab`, and right-edge `YearJumpRail`.
public struct LibraryHomeView: View {
    @Environment(AppModel.self) private var model

    public let searchQuery: String
    @Binding public var mediaFilter: PostcardMediaFilter
    public let onOpenDetail: (_ mediaID: Int64, _ contextIDs: [Int64]) -> Void
    public let onOpenDetailWithMoments: ((_ mediaID: Int64, _ contextIDs: [Int64], _ matchedMoments: [Double]) -> Void)?

    @State private var debouncedQuery = ""
    @State private var sort: PostcardGridSort = .newestFirst
    @State private var groupByDay = false
    @State private var includeHidden = false
    @State private var gpsFilter: GPSLocationFilter = .all
    @State private var subjectIDs: Set<Int64> = []
    @State private var thumbnailSide: Double = 140
    @State private var showDateFilter = false

    @State private var metadata = PostcardGridMetadata.empty
    @State private var hybridResult = PostcardHybridSearchResult.empty
    @State private var hasLoadedOnce = false
    @State private var reloadToken = 0
    @State private var mutationToken = 0
    @State private var selectedMediaID: Int64?
    @State private var activeYear: Int?
    @State private var jumpRequest: PostcardYearJumpRequest?

    public init(
        searchQuery: String,
        mediaFilter: Binding<PostcardMediaFilter>,
        onOpenDetail: @escaping (_ mediaID: Int64, _ contextIDs: [Int64]) -> Void,
        onOpenDetailWithMoments: ((_ mediaID: Int64, _ contextIDs: [Int64], _ matchedMoments: [Double]) -> Void)? = nil
    ) {
        self.searchQuery = searchQuery
        self._mediaFilter = mediaFilter
        self.onOpenDetail = onOpenDetail
        self.onOpenDetailWithMoments = onOpenDetailWithMoments
    }

    private var mediaKind: MediaKindFilter { mediaFilter.gridKindFilter }

    private var filterableSubjects: [Subject] { model.subjects.filter { $0.foundCount > 0 } }

    private var activeFilter: MediaGridFilter {
        model.makeMediaGridFilter(
            kind: mediaKind,
            includeHidden: includeHidden,
            gpsFilter: gpsFilter,
            placeID: nil,
            query: debouncedQuery.isEmpty ? nil : debouncedQuery,
            // A thing deleted or emptied in Settings has no button, so it must not keep filtering.
            subjectIDs: subjectIDs.intersection(filterableSubjects.map(\.id))
        )
    }

    private struct MetadataLoadKey: Equatable {
        let filter: MediaGridFilter
        let sort: PostcardGridSort
        let totalMedia: Int
        let locatedMedia: Int
        let folderCount: Int
        let isVisualSearchReady: Bool
        let mutationToken: Int
    }

    private var metadataKey: MetadataLoadKey {
        MetadataLoadKey(
            filter: activeFilter,
            sort: sort,
            totalMedia: model.libraryStatus?.totalMedia ?? 0,
            locatedMedia: model.libraryStatus?.locatedMedia ?? 0,
            folderCount: model.folders.count,
            isVisualSearchReady: model.visualSearchStatus.isReady,
            mutationToken: mutationToken
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            controlsRow
            Divider().overlay(PostcardTheme.hairlineBorder)
            gridBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: searchQuery) {
            let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                debouncedQuery = ""
                hybridResult = .empty
                if sort == .bestMatch {
                    sort = .newestFirst
                }
                return
            }
            let wasEmpty = debouncedQuery.isEmpty
            debouncedQuery = trimmed
            if wasEmpty {
                sort = .bestMatch
            }
        }
        .task { model.startAspectBackfillIfNeeded() }
        .task { await model.refreshSubjects() }
        .task(id: metadataKey) {
            if debouncedQuery.isEmpty {
                let next = await model.loadGridMetadata(filter: activeFilter, sort: sort.mediaGridSort)
                guard !Task.isCancelled else { return }
                // Indexing posts reloads every few items without changing the grid; a reset would flicker and scroll to top.
                if hasLoadedOnce, next == metadata, hybridResult == .empty { return }
                hybridResult = .empty
                metadata = next
                hasLoadedOnce = true
                reloadToken &+= 1
                if next.totalCount == 0 {
                    selectedMediaID = nil
                    activeYear = nil
                } else if activeYear == nil {
                    activeYear = next.yearOffsets.first?.year
                }
            } else {
                let result = await model.searchHybrid(query: debouncedQuery, filter: activeFilter, sort: sort)
                guard !Task.isCancelled else { return }
                let next = PostcardGridMetadata(totalCount: result.rows.count, yearOffsets: result.yearOffsets)
                if hasLoadedOnce, result == hybridResult, next == metadata { return }
                hybridResult = result
                metadata = next
                hasLoadedOnce = true
                reloadToken &+= 1
                if next.totalCount == 0 {
                    selectedMediaID = nil
                    activeYear = nil
                } else {
                    activeYear = next.yearOffsets.first?.year
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .postcardLibraryDidMutate)) { _ in
            mutationToken &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .postcardGridShouldReload)) { _ in
            mutationToken &+= 1
        }
    }

    // MARK: - Controls Row

    private var controlsRow: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                PostcardGlassGroup(spacing: 10) {
                    HStack(spacing: 8) {
                        mediaFilterControl

                        dateFilterButton

                        Menu {
                            Picker("Sort", selection: $sort) {
                                if !debouncedQuery.isEmpty {
                                    Text("Best match").tag(PostcardGridSort.bestMatch)
                                }
                                Text("Newest first").tag(PostcardGridSort.newestFirst)
                                Text("Oldest first").tag(PostcardGridSort.oldestFirst)
                            }
                            .pickerStyle(.inline)
                        } label: {
                            PostcardGlassLabel(title: sortTitle, systemImage: "arrow.up.arrow.down", chevron: true)
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Sort order")

                        Button { groupByDay.toggle() } label: {
                            PostcardGlassLabel(title: "Group by day", systemImage: "calendar.day.timeline.left", active: groupByDay)
                        }
                        .buttonStyle(.plain)
                        .disabled(sort == .bestMatch)
                        .help("Group items into day sections")

                        ForEach(filterableSubjects) { subject in
                            let active = subjectIDs.contains(subject.id)
                            Button {
                                if active { subjectIDs.remove(subject.id) } else { subjectIDs.insert(subject.id) }
                            } label: {
                                PostcardGlassLabel(title: subject.displayName,
                                                   systemImage: subject.kind == .me ? "person.crop.circle" : "tag", active: active)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .help(subject.kind == .me ? "Show only photos of you" : "Show only photos with \(subject.displayName)")
                        }

                        Button { includeHidden.toggle() } label: {
                            PostcardGlassLabel(title: "Hidden", systemImage: includeHidden ? "eye" : "eye.slash", active: includeHidden)
                        }
                        .buttonStyle(.plain)
                        .help("Include hidden photos and videos")

                        Menu {
                            Picker("GPS", selection: $gpsFilter) {
                                Text("All GPS").tag(GPSLocationFilter.all)
                                Text("Real GPS").tag(GPSLocationFilter.realOnly)
                                Text("With inferred").tag(GPSLocationFilter.withInferred)
                            }
                            .pickerStyle(.inline)
                        } label: {
                            PostcardGlassLabel(title: gpsTitle, systemImage: "location", chevron: true, active: gpsFilter != .all)
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Filter by GPS availability")

                        HStack(spacing: 6) {
                            Image(systemName: "photo")
                                .font(.caption2)
                                .foregroundStyle(PostcardTheme.secondaryInk)
                            Slider(value: $thumbnailSide, in: 64...256)
                                .frame(width: 96)
                                .controlSize(.small)
                                .help("Thumbnail size")
                            Image(systemName: "photo")
                                .font(.callout)
                                .foregroundStyle(PostcardTheme.secondaryInk)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .postcardGlass()
                    }
                    .padding(.vertical, 1)
                }
            }

            Text(matchCountLabel)
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundStyle(PostcardTheme.secondaryInk)
                .animation(.snappy(duration: 0.2, extraBounce: 0), value: matchCountLabel)
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(PostcardTheme.topBarBackground.opacity(0.65))
    }

    private var mediaFilterControl: some View {
        HStack(spacing: 2) {
            ForEach(PostcardMediaFilter.allCases) { item in
                let selected = mediaFilter == item
                Button { mediaFilter = item } label: {
                    Text(item.label)
                        .font(.callout.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? PostcardTheme.activePillInk : PostcardTheme.primaryInk)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(selected ? PostcardTheme.activePillFill : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .postcardGlass()
    }

    private var sortTitle: String {
        switch sort {
        case .bestMatch: "Best match"
        case .newestFirst: "Newest first"
        case .oldestFirst: "Oldest first"
        }
    }

    private var gpsTitle: String {
        switch gpsFilter {
        case .all: "All GPS"
        case .realOnly: "Real GPS"
        case .withInferred: "With inferred"
        }
    }

    private var dateFilterButton: some View {
        Button {
            showDateFilter.toggle()
        } label: {
            PostcardGlassLabel(title: dateFilterTitle, systemImage: "calendar", active: model.filter.isActive)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showDateFilter, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                FiltersView()
                    .environment(model)
            }
            .padding(14)
            .frame(width: 288)
        }
        .help("Filter by Year and Month")
    }

    private var dateFilterTitle: String {
        guard model.filter.isActive else { return "Year / Month" }
        var parts: [String] = []
        if !model.filter.years.isEmpty {
            let ys = model.filter.years.sorted()
            if ys.count <= 2 {
                parts.append(ys.map(String.init).joined(separator: ", "))
            } else {
                parts.append("\(ys.count) yrs")
            }
        }
        if !model.filter.months.isEmpty {
            parts.append("\(model.filter.months.count) mo")
        }
        return parts.joined(separator: " · ")
    }

    private var matchCountLabel: String {
        let count = metadata.totalCount
        if !debouncedQuery.isEmpty || hasSecondaryFilters {
            return count == 1 ? "1 match" : "\(count.formatted()) matches"
        }
        return count == 1 ? "1 item" : "\(count.formatted()) items"
    }

    private var hasSecondaryFilters: Bool {
        model.filter.isActive || mediaKind != .all || gpsFilter != .all || includeHidden || !activeFilter.subjectIDs.isEmpty
    }

    // MARK: - Grid Body

    @ViewBuilder
    private var gridBody: some View {
        if !hasLoadedOnce {
            Color.clear
        } else if metadata.totalCount == 0 {
            emptyState
        } else {
            HStack(spacing: 0) {
                PostcardCollectionView(
                    model: model,
                    filter: activeFilter,
                    sort: sort.mediaGridSort,
                    groupByDay: groupByDay && sort != .bestMatch,
                    thumbnailSide: CGFloat(thumbnailSide),
                    totalCount: metadata.totalCount,
                    yearOffsets: metadata.yearOffsets,
                    reloadToken: reloadToken,
                    jumpRequest: jumpRequest,
                    preloadedRows: debouncedQuery.isEmpty ? nil : hybridResult.rows,
                    matchedMomentsByID: debouncedQuery.isEmpty ? [:] : hybridResult.matchedMomentsByID,
                    selectedMediaID: $selectedMediaID,
                    activeYear: $activeYear,
                    onOpenDetail: onOpenDetail,
                    onOpenDetailWithMoments: onOpenDetailWithMoments
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !metadata.yearOffsets.isEmpty {
                    YearJumpRail(
                        yearOffsets: metadata.yearOffsets,
                        activeYear: activeYear
                    ) { offset in
                        jumpRequest = PostcardYearJumpRequest(targetIndex: offset.firstIndex)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.folders.isEmpty {
            ContentUnavailableView {
                Label("No Folders Added", systemImage: "photo.on.rectangle.angled")
            } description: {
                Text("Add a folder of travel photos and videos to build your Postcard library.")
            } actions: {
                Button("Add Folder…") { model.presentAddFolderPanel() }
                    .buttonStyle(.borderedProminent)
                    .tint(PostcardTheme.routeAccent)
            }
        } else if (model.libraryStatus?.totalMedia ?? 0) == 0 {
            ContentUnavailableView {
                Label("Library Not Scanned Yet", systemImage: "externaldrive")
            } description: {
                Text("Scan your added folders to index photos and videos.")
            } actions: {
                Button("Scan All Folders") { model.startScan() }
                    .buttonStyle(.borderedProminent)
                    .tint(PostcardTheme.routeAccent)
                    .disabled(model.isScanning)
            }
        } else {
            ContentUnavailableView {
                Label("Nothing Matches", systemImage: "magnifyingglass")
            } description: {
                Text("Try clearing your search query or adjusting the Year / Month, GPS, or hidden filters.")
            } actions: {
                if hasSecondaryFilters {
                    Button("Clear Filters") {
                        model.filter = PlaceFilter()
                        gpsFilter = .all
                        includeHidden = false
                        subjectIDs = []
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }
}
