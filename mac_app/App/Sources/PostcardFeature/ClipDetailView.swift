import AppCore
import AppKit
import GalleryFeature
import MapKit
import SwiftUI
import TLEModels

/// Screen 2: Clip and Photo Detail Workspace with breadcrumb header, `←`/`→`/`Esc` navigation,
/// `ClipPlayerStage`, three horizontal related thumbnail strips, and the non-destructive SQLite
/// inspector panel.
public struct ClipDetailView: View {
    @Environment(AppModel.self) private var model

    @Binding public var route: PostcardDetailRoute
    public let onBack: () -> Void
    public let onShowOnMap: (PostcardMediaDetail) -> Void

    @State private var detail: PostcardMediaDetail?
    @State private var isLoading = true
    @State private var isOffline = false
    @State private var loadedStageImage: NSImage?

    @State private var listItems: [MediaGridRow] = []
    @State private var folderNeighbors: [MediaGridRow] = []
    @State private var visuallySimilar: [VisuallySimilarItem] = []

    @State private var storyDraft = ""
    /// Direction of the last navigation, so the stage slides the way the user moved.
    @State private var slideForward = true
    @State private var newKeyword = ""
    @State private var isTranscriptExpanded = false
    @State private var showLocationSheet = false
    @State private var didCopyFeedback = false

    @FocusState private var focusedField: InspectorField?
    /// The view itself must hold focus or ←/→ never reach `onKeyPress`.
    @FocusState private var rootFocused: Bool

    private enum InspectorField: Hashable {
        case story
        case keyword
    }

    public init(
        route: Binding<PostcardDetailRoute>,
        onBack: @escaping () -> Void,
        onShowOnMap: @escaping (PostcardMediaDetail) -> Void
    ) {
        self._route = route
        self.onBack = onBack
        self.onShowOnMap = onShowOnMap
    }

    private var currentIndex: Int? {
        route.contextIDs.firstIndex(of: route.mediaID)
    }

    private var breadcrumbText: String {
        if let idx = currentIndex {
            return "\(route.sourceTitle) · \(idx + 1) of \(route.contextIDs.count)"
        }
        return route.sourceTitle
    }

    private var canStepPrevious: Bool {
        guard let idx = currentIndex else { return false }
        return idx > 0
    }

    private var canStepNext: Bool {
        guard let idx = currentIndex else { return false }
        return idx + 1 < route.contextIDs.count
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(PostcardTheme.hairlineBorder)

            if let detail {
                HStack(spacing: 0) {
                    leftStageColumn(detail)
                    Divider().overlay(PostcardTheme.hairlineBorder)
                    inspectorColumn(detail)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "Item Not Found",
                    systemImage: "photo.badge.exclamationmark",
                    description: Text("This media record is no longer in the library.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(PostcardTheme.canvasBackground)
        .task(id: route.mediaID) {
            await loadDetailAndRelated()
        }
        .focusable()
        .focused($rootFocused)
        .focusEffectDisabled()
        .onAppear { rootFocused = true }
        .onChange(of: focusedField) { oldValue, newValue in
            if newValue == nil { rootFocused = true }
            if oldValue == .story && newValue != .story {
                commitStoryDraftIfNeeded()
            }
        }
        .onDisappear {
            commitStoryDraftIfNeeded()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            Task { await refreshOfflineStatus() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            Task { await refreshOfflineStatus() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshOfflineStatus() }
        }
        .onKeyPress(.leftArrow) {
            guard focusedField == nil else { return .ignored }
            step(-1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard focusedField == nil else { return .ignored }
            step(1)
            return .handled
        }
        .onKeyPress(.space) {
            guard focusedField == nil, detail?.kind == .video else { return .ignored }
            NotificationCenter.default.post(name: .postcardToggleStagePlayback, object: nil)
            return .handled
        }
        .onKeyPress(.escape) {
            if focusedField != nil {
                focusedField = nil
                return .handled
            }
            onBack()
            return .handled
        }
        .sheet(isPresented: $showLocationSheet) {
            if let detail {
                LocationOverrideSheet(
                    filename: (detail.path as NSString).lastPathComponent,
                    initialCoordinate: detail.effectiveCoordinate
                ) { coord in
                    Task {
                        if let updated = await model.setMediaManualLocation(
                            mediaID: detail.id,
                            lat: coord.latitude,
                            lon: coord.longitude
                        ) {
                            self.detail = updated
                        }
                    }
                }
            }
        }
    }

    // MARK: - Header Breadcrumb

    private var headerBar: some View {
        HStack(spacing: 12) {
            Button {
                onBack()
            } label: {
                Label("Back to \(route.sourceTitle)", systemImage: "chevron.left")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Back (Esc)")

            Text(breadcrumbText)
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(PostcardTheme.primaryInk)
                .lineLimit(1)

            if let detail {
                if let place = detail.placeName, !place.isEmpty {
                    Text("·")
                        .foregroundStyle(PostcardTheme.secondaryInk)
                    Text(place)
                        .font(.callout)
                        .foregroundStyle(PostcardTheme.secondaryInk)
                        .lineLimit(1)
                }
                Text("·")
                    .foregroundStyle(PostcardTheme.secondaryInk)
                Text((detail.path as NSString).lastPathComponent)
                    .font(.callout)
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                Button {
                    step(-1)
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 22, height: 18)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canStepPrevious)
                .help("Previous item (←)")

                Button {
                    step(1)
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 22, height: 18)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canStepNext)
                .help("Next item (→)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(PostcardTheme.topBarBackground.opacity(0.75))
    }

    // MARK: - Left Column (Stage + Related Strips)

    private func leftStageColumn(_ detail: PostcardMediaDetail) -> some View {
        VStack(spacing: 12) {
            ZStack {
                ClipPlayerStage(
                    detail: detail,
                    matchedMoments: route.matchedMoments,
                    isOffline: isOffline,
                    onLoadedImage: { loadedStageImage = $0 }
                )
                .id(detail.id)
                .transition(.asymmetric(
                    insertion: .move(edge: slideForward ? .trailing : .leading).combined(with: .opacity),
                    removal: .move(edge: slideForward ? .leading : .trailing).combined(with: .opacity)
                ))
            }
            .frame(maxWidth: .infinity, minHeight: 280, maxHeight: .infinity)
            .clipped()
            .animation(.easeInOut(duration: 0.28), value: detail.id)

            relatedStripsSection(detail)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func relatedStripsSection(_ detail: PostcardMediaDetail) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 10) {
                RelatedStripRow(
                    title: "From this list",
                    items: listItems.map { RelatedStripItem(row: $0, isSameDay: false) },
                    activeMediaID: detail.id,
                    emptyText: "No other items in this list"
                ) { selected in
                    openFromList(selected.id)
                }

                RelatedStripRow(
                    title: "From this folder",
                    items: folderNeighbors.map { RelatedStripItem(row: $0, isSameDay: false) },
                    activeMediaID: detail.id,
                    emptyText: "No neighboring files in this folder"
                ) { selected in
                    openFromStrip(
                        selected.id,
                        stripIDs: folderNeighbors.map(\.id),
                        sourceTitle: "Folder"
                    )
                }

                RelatedStripRow(
                    title: "Visually similar",
                    items: visuallySimilar.map { RelatedStripItem(row: $0.row, isSameDay: $0.isSameDay) },
                    activeMediaID: detail.id,
                    emptyText: model.visualSearchStatus.isReady
                        ? "No visually similar items found"
                        : "Visual index not loaded"
                ) { selected in
                    openFromStrip(
                        selected.id,
                        stripIDs: visuallySimilar.map(\.id),
                        sourceTitle: "Similar"
                    )
                }
            }
            .padding(10)
        }
        .frame(height: 248)
        .background(PostcardTheme.cardSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1)
        )
    }

    // MARK: - Right Inspector Panel

    private func inspectorColumn(_ detail: PostcardMediaDetail) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 14) {
                fileDetailsCard(detail)
                locationCard(detail)
                quickActionsCard(detail)
                storyAndTranscriptCard(detail)
                tagsCard(detail)
            }
            .padding(14)
        }
        .frame(width: 348)
        .background(PostcardTheme.topBarBackground.opacity(0.45))
    }

    // MARK: File Details Card

    private func fileDetailsCard(_ detail: PostcardMediaDetail) -> some View {
        let filename = (detail.path as NSString).lastPathComponent
        let folderPath = (detail.path as NSString).deletingLastPathComponent

        return inspectorCard {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(filename)
                        .font(.headline)
                        .foregroundStyle(PostcardTheme.primaryInk)
                        .textSelection(.enabled)
                    Text(Self.formattedCaptureDate(detail.capturedLocal))
                        .font(.callout)
                        .foregroundStyle(PostcardTheme.secondaryInk)
                }

                Spacer(minLength: 8)

                Button {
                    Task {
                        if let updated = await model.setMediaFavorite(
                            mediaID: detail.id,
                            isFavorite: !detail.isFavorite
                        ) {
                            self.detail = updated
                        }
                    }
                } label: {
                    Image(systemName: detail.isFavorite ? "heart.fill" : "heart")
                        .font(.title3)
                        .foregroundStyle(detail.isFavorite ? PostcardTheme.favoriteAccent : PostcardTheme.secondaryInk)
                }
                .buttonStyle(.plain)
                .help(detail.isFavorite ? "Remove from Favourites" : "Mark as Favourite")
            }

            Divider().overlay(PostcardTheme.hairlineBorder)

            VStack(alignment: .leading, spacing: 6) {
                detailRow(label: "Folder", value: folderPath)
                if let camera = detail.cameraModel, !camera.isEmpty {
                    detailRow(label: "Camera", value: camera)
                }
                if let duration = detail.durationSec, duration > 0 {
                    detailRow(label: "Duration", value: ClipPlayerStage.clock(duration))
                }
                detailRow(label: "Type", value: detail.kind == .video ? "Video" : "Photo")
            }

            Divider().overlay(PostcardTheme.hairlineBorder)

            Toggle(
                isOn: Binding(
                    get: { detail.isHidden },
                    set: { nextHidden in
                        Task {
                            if let updated = await model.setMediaHidden(
                                mediaID: detail.id,
                                isHidden: nextHidden
                            ) {
                                self.detail = updated
                            }
                        }
                    }
                )
            ) {
                Label("Hide from Library", systemImage: detail.isHidden ? "eye.slash.fill" : "eye.slash")
                    .font(.callout)
                    .foregroundStyle(PostcardTheme.primaryInk)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(PostcardTheme.secondaryInk)
                .frame(width: 62, alignment: .leading)
            Text(value)
                .font(.caption)
                .foregroundStyle(PostcardTheme.primaryInk)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(value)
        }
    }

    // MARK: Location Card

    private func locationCard(_ detail: PostcardMediaDetail) -> some View {
        let coord = detail.effectiveCoordinate
        let isInferred = !detail.locationOverridden && detail.gpsSource == .inferred && coord != nil

        return inspectorCard {
            HStack {
                Text("Location")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PostcardTheme.primaryInk)

                Spacer()

                if isInferred {
                    HStack(spacing: 4) {
                        Text("?")
                            .font(.caption2.bold())
                        Text("Inferred location")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(PostcardPalette.night)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(PostcardTheme.inferredAccent, in: Capsule())
                } else if detail.locationOverridden && coord != nil {
                    Text("Manual")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(PostcardTheme.primaryInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(PostcardTheme.mutedPillFill, in: Capsule())
                }
            }

            if let coord {
                DetailLocationMiniMap(coordinate: coord, isInferred: isInferred)
                    .frame(height: 148)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isInferred ? PostcardTheme.inferredAccent : PostcardTheme.hairlineBorder,
                                style: isInferred
                                    ? StrokeStyle(lineWidth: 1.5, dash: [5, 4])
                                    : StrokeStyle(lineWidth: 1)
                            )
                    )

                if let placeName = detail.placeName, !placeName.isEmpty {
                    Text(placeName)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(PostcardTheme.primaryInk)
                }

                Text(String(format: "%.5f, %.5f", coord.latitude, coord.longitude))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .textSelection(.enabled)

                if isInferred {
                    inferredAttribution(detail)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "location.slash")
                        .foregroundStyle(PostcardTheme.secondaryInk)
                    Text(detail.locationOverridden ? "Location cleared" : "No GPS coordinates")
                        .font(.callout)
                        .foregroundStyle(PostcardTheme.secondaryInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .padding(.horizontal, 10)
                .background(PostcardTheme.secondarySurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: 8) {
                Button {
                    showLocationSheet = true
                } label: {
                    Label("Move", systemImage: "mappin.and.ellipse")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    Task {
                        if let updated = await model.clearMediaLocation(mediaID: detail.id) {
                            self.detail = updated
                        }
                    }
                } label: {
                    Label("Clear", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(coord == nil)
            }
        }
    }

    @ViewBuilder
    private func inferredAttribution(_ detail: PostcardMediaDetail) -> some View {
        let anchorName = detail.inferredAnchorPath.map { ($0 as NSString).lastPathComponent }
        let deltaLabel = detail.inferredDeltaSec.map(Self.formattedDelta)

        VStack(alignment: .leading, spacing: 2) {
            if let anchorName {
                Text("Borrowed from \(anchorName)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(PostcardTheme.primaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let deltaLabel {
                Text("Time offset: \(deltaLabel)")
                    .font(.caption2)
                    .foregroundStyle(PostcardTheme.secondaryInk)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PostcardTheme.inferredAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(PostcardTheme.inferredAccent.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
    }

    // MARK: Quick Actions Card

    private func quickActionsCard(_ detail: PostcardMediaDetail) -> some View {
        let folderPath = (detail.path as NSString).deletingLastPathComponent
        let canOpenFolder = !folderPath.isEmpty && FileManager.default.fileExists(atPath: folderPath)
        let canShowOnMap = detail.effectiveCoordinate != nil || detail.placeID != nil

        return inspectorCard {
            Text("Quick actions")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PostcardTheme.primaryInk)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                Button {
                    copyToPasteboard(detail)
                } label: {
                    Label(didCopyFeedback ? "Copied" : "Copy", systemImage: didCopyFeedback ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    model.revealInFinder(paths: [detail.path])
                } label: {
                    Label("Reveal in Finder", systemImage: "magnifyingglass.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isOffline)

                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: folderPath))
                } label: {
                    Label("Open Folder", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canOpenFolder)

                Button {
                    onShowOnMap(detail)
                } label: {
                    Label("Show on Map", systemImage: "map")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canShowOnMap)
            }
        }
    }

    // MARK: Story & Transcript Card

    private func storyAndTranscriptCard(_ detail: PostcardMediaDetail) -> some View {
        let isStoryDirty = storyDraft != (detail.storyText ?? "")

        return inspectorCard {
            HStack {
                Text("What's happening")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PostcardTheme.primaryInk)
                Spacer()
                if isStoryDirty {
                    Button("Save") {
                        commitStoryDraftIfNeeded()
                        focusedField = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PostcardTheme.routeAccent)
                    .controlSize(.mini)
                }
            }

            TextField(
                "Describe what's happening in this photo or clip…",
                text: $storyDraft,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(.callout)
            .lineLimit(3...7)
            .padding(8)
            .background(PostcardTheme.secondarySurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        focusedField == .story ? PostcardTheme.activePillFill : PostcardTheme.hairlineBorder,
                        lineWidth: 1
                    )
            )
            .focused($focusedField, equals: .story)
            .onSubmit {
                commitStoryDraftIfNeeded()
                focusedField = nil
            }

            if let transcript = detail.transcriptText?.trimmingCharacters(in: .whitespacesAndNewlines),
               !transcript.isEmpty {
                Divider().overlay(PostcardTheme.hairlineBorder)

                DisclosureGroup(isExpanded: $isTranscriptExpanded) {
                    Text(transcript)
                        .font(.caption)
                        .foregroundStyle(PostcardTheme.primaryInk)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                } label: {
                    Text("Transcript")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(PostcardTheme.primaryInk)
                }
            }
        }
    }

    // MARK: Tags Card

    private func tagsCard(_ detail: PostcardMediaDetail) -> some View {
        let keywords = detail.tags.filter { $0.groupKind == .keyword }
        let actions = detail.tags.filter { $0.groupKind == .action }
        let picture = detail.tags.filter { $0.groupKind == .picture }
        let sounds = detail.tags.filter { $0.groupKind == .sound }

        return inspectorCard {
            Text("Tags")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PostcardTheme.primaryInk)

            VStack(alignment: .leading, spacing: 6) {
                Text("Your keywords")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PostcardTheme.secondaryInk)

                if !keywords.isEmpty {
                    TagFlowLayout(spacing: 6) {
                        ForEach(keywords, id: \.self) { tag in
                            tagChip(tag, pillFill: PostcardTheme.activePillFill.opacity(0.28))
                        }
                    }
                }

                HStack(spacing: 6) {
                    TextField("Add…", text: $newKeyword)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(PostcardTheme.secondarySurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(
                                    focusedField == .keyword ? PostcardTheme.activePillFill : PostcardTheme.hairlineBorder,
                                    lineWidth: 1
                                )
                        )
                        .focused($focusedField, equals: .keyword)
                        .onSubmit { submitNewKeyword() }

                    Button("Add") {
                        submitNewKeyword()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if !actions.isEmpty {
                autoTagGroup(title: "Actions", tags: actions)
            }
            if !picture.isEmpty {
                autoTagGroup(title: "In the picture", tags: picture)
            }
            if !sounds.isEmpty {
                autoTagGroup(title: "Sounds", tags: sounds)
            }
        }
    }

    private func autoTagGroup(title: String, tags: [MediaTag]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().overlay(PostcardTheme.hairlineBorder)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(PostcardTheme.secondaryInk)
            TagFlowLayout(spacing: 6) {
                ForEach(tags, id: \.self) { tag in
                    tagChip(tag, pillFill: PostcardTheme.mutedPillFill)
                }
            }
        }
    }

    private func tagChip(_ tag: MediaTag, pillFill: Color) -> some View {
        HStack(spacing: 4) {
            Text(tag.label.replacingOccurrences(of: "_", with: " "))
                .font(.caption)
                .foregroundStyle(PostcardTheme.primaryInk)
                .lineLimit(1)

            Button {
                Task {
                    if let updated = await model.removeOrHideMediaTag(
                        mediaID: tag.mediaID,
                        groupKind: tag.groupKind,
                        label: tag.label
                    ) {
                        self.detail = updated
                    }
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(PostcardTheme.secondaryInk)
            }
            .buttonStyle(.plain)
            .help("Remove tag")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(pillFill, in: Capsule())
        .overlay(Capsule().strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1))
    }

    private func inspectorCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PostcardTheme.cardSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(PostcardTheme.hairlineBorder, lineWidth: 1)
        )
    }

    // MARK: - Data & Actions

    private func loadDetailAndRelated() async {
        let targetID = route.mediaID
        isLoading = detail == nil
        loadedStageImage = nil

        let loaded = await model.loadMediaDetail(mediaID: targetID)
        guard !Task.isCancelled else { return }
        isLoading = false
        detail = loaded
        storyDraft = loaded?.storyText ?? ""
        isTranscriptExpanded = false

        guard let loaded else {
            listItems = []
            folderNeighbors = []
            visuallySimilar = []
            isOffline = false
            return
        }

        await refreshOfflineStatus(forPath: loaded.path)
        guard !Task.isCancelled else { return }

        let listWindowIDs = Self.windowedIDs(around: targetID, in: route.contextIDs, radius: 30)
        async let listFetch = model.loadMediaRows(ids: listWindowIDs)
        async let folderFetch = model.loadFolderNeighbors(mediaID: targetID, limit: 40)
        async let similarFetch = model.loadVisuallySimilar(
            mediaID: targetID,
            capturedLocal: loaded.capturedLocal,
            limit: 20
        )

        let (listRows, folderRows, similarRows) = await (listFetch, folderFetch, similarFetch)
        guard !Task.isCancelled else { return }
        listItems = listRows
        folderNeighbors = folderRows
        visuallySimilar = similarRows
    }

    private func refreshOfflineStatus(forPath explicitPath: String? = nil) async {
        guard let path = explicitPath ?? detail?.path else { return }
        let available = await Task.detached(priority: .userInitiated) {
            FileManager.default.fileExists(atPath: path)
        }.value
        guard !Task.isCancelled else { return }
        isOffline = !available
    }

    private func noteSlide(to id: Int64) {
        if let from = route.contextIDs.firstIndex(of: route.mediaID), let to = route.contextIDs.firstIndex(of: id) {
            slideForward = to >= from
        } else {
            slideForward = true
        }
    }

    private func step(_ delta: Int) {
        guard let idx = currentIndex else { return }
        let next = idx + delta
        guard route.contextIDs.indices.contains(next) else { return }
        slideForward = delta > 0
        commitStoryDraftIfNeeded()
        focusedField = nil
        route = PostcardDetailRoute(
            mediaID: route.contextIDs[next],
            contextIDs: route.contextIDs,
            sourceTitle: route.sourceTitle
        )
    }

    private func openFromList(_ id: Int64) {
        guard id != route.mediaID else { return }
        noteSlide(to: id)
        commitStoryDraftIfNeeded()
        focusedField = nil
        route = PostcardDetailRoute(
            mediaID: id,
            contextIDs: route.contextIDs,
            sourceTitle: route.sourceTitle
        )
    }

    private func openFromStrip(_ id: Int64, stripIDs: [Int64], sourceTitle: String) {
        guard id != route.mediaID else { return }
        noteSlide(to: id)
        commitStoryDraftIfNeeded()
        focusedField = nil
        if route.contextIDs.contains(id) {
            route = PostcardDetailRoute(
                mediaID: id,
                contextIDs: route.contextIDs,
                sourceTitle: route.sourceTitle
            )
        } else {
            route = PostcardDetailRoute(
                mediaID: id,
                contextIDs: stripIDs.isEmpty ? [id] : stripIDs,
                sourceTitle: sourceTitle
            )
        }
    }

    private func commitStoryDraftIfNeeded() {
        guard let detail else { return }
        let existing = detail.storyText ?? ""
        guard storyDraft != existing else { return }
        let textToSave = storyDraft
        Task {
            if let updated = await model.setMediaStoryText(mediaID: detail.id, text: textToSave) {
                if self.detail?.id == updated.id {
                    self.detail = updated
                    self.storyDraft = updated.storyText ?? ""
                }
            }
        }
    }

    private func submitNewKeyword() {
        guard let detail else { return }
        let trimmed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        newKeyword = ""
        Task {
            if let updated = await model.addMediaKeyword(mediaID: detail.id, label: trimmed) {
                self.detail = updated
            }
        }
    }

    private func copyToPasteboard(_ detail: PostcardMediaDetail) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let fileURL = URL(fileURLWithPath: detail.path)
        if !isOffline {
            if detail.kind == .photo, let image = loadedStageImage ?? NSImage(contentsOf: fileURL) {
                pb.writeObjects([image, fileURL as NSURL])
            } else {
                pb.writeObjects([fileURL as NSURL])
            }
        } else {
            pb.setString(detail.path, forType: .string)
        }
        didCopyFeedback = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            didCopyFeedback = false
        }
    }

    // MARK: - Formatting

    private static func windowedIDs(around targetID: Int64, in ids: [Int64], radius: Int) -> [Int64] {
        guard ids.count > radius * 2 + 1, let idx = ids.firstIndex(of: targetID) else {
            return ids
        }
        let lo = max(0, idx - radius)
        let hi = min(ids.count, idx + radius + 1)
        return Array(ids[lo..<hi])
    }

    private static let gmtCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .gmt
        return c
    }()

    private static func formattedCaptureDate(_ capturedLocal: String?) -> String {
        guard let capturedLocal, let dt = LocalDateTime(isoString: capturedLocal) else {
            return "Unknown capture date"
        }
        if let date = gmtCalendar.date(from: DateComponents(
            year: dt.year,
            month: dt.month,
            day: dt.day,
            hour: dt.hour,
            minute: dt.minute,
            second: dt.second
        )) {
            let dayPart = date.formatted(
                Date.FormatStyle(timeZone: .gmt)
                    .weekday(.abbreviated)
                    .day()
                    .month(.abbreviated)
                    .year()
            )
            let timePart = String(format: "%02d:%02d:%02d", dt.hour, dt.minute, dt.second)
            return "\(dayPart) · \(timePart)"
        }
        return capturedLocal.replacingOccurrences(of: "T", with: " ")
    }

    private static func formattedDelta(_ seconds: Int) -> String {
        let absSec = abs(seconds)
        if absSec < 60 {
            return "\(absSec)s"
        }
        let mins = absSec / 60
        let remSec = absSec % 60
        if mins < 60 {
            return remSec == 0 ? "\(mins)m" : "\(mins)m \(remSec)s"
        }
        let hours = mins / 60
        let remMin = mins % 60
        return remMin == 0 ? "\(hours)h" : "\(hours)h \(remMin)m"
    }
}

// MARK: - Related Strip UI

private struct RelatedStripItem: Identifiable, Hashable {
    var id: Int64 { row.id }
    let row: MediaGridRow
    let isSameDay: Bool
}

private struct RelatedStripRow: View {
    let title: String
    let items: [RelatedStripItem]
    let activeMediaID: Int64
    let emptyText: String
    let onSelect: (RelatedStripItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PostcardTheme.primaryInk)
                if !items.isEmpty {
                    Text("\(items.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(PostcardTheme.secondaryInk)
                }
            }

            if items.isEmpty {
                Text(emptyText)
                    .font(.caption)
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .frame(height: 50, alignment: .leading)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 8) {
                            ForEach(items) { item in
                                RelatedStripThumbnail(
                                    item: item,
                                    isActive: item.id == activeMediaID
                                )
                                .id(item.id)
                                .onTapGesture {
                                    onSelect(item)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .onAppear {
                        if items.contains(where: { $0.id == activeMediaID }) {
                            proxy.scrollTo(activeMediaID, anchor: .center)
                        }
                    }
                    .onChange(of: activeMediaID) { _, newID in
                        if items.contains(where: { $0.id == newID }) {
                            withAnimation(.easeOut(duration: 0.16)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                }
                .frame(height: 58)
            }
        }
    }
}

private struct RelatedStripThumbnail: View {
    let item: RelatedStripItem
    let isActive: Bool

    @State private var image: NSImage?
    @State private var isOffline = false

    private let thumbSize = CGSize(width: 74, height: 54)

    var body: some View {
        ZStack {
            if isOffline {
                VStack(spacing: 2) {
                    Image(systemName: "externaldrive.badge.xmark")
                        .font(.caption2)
                        .foregroundStyle(PostcardTheme.inferredAccent)
                    Text("Offline")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(PostcardTheme.secondaryInk)
                }
                .frame(width: thumbSize.width, height: thumbSize.height)
                .background(PostcardTheme.secondarySurface)
            } else if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: thumbSize.width, height: thumbSize.height)
                    .clipped()
                    .contentShape(Rectangle())  // clicks stay inside the frame, not the overflow
            } else {
                PostcardTheme.secondarySurface
                    .frame(width: thumbSize.width, height: thumbSize.height)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if item.row.kind == .video && !isOffline {
                HStack(spacing: 2) {
                    Image(systemName: "play.fill").font(.system(size: 6))
                    Text(item.row.durationSec.map(ClipPlayerStage.clock) ?? "Video")
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.68), in: Capsule())
                .padding(3)
            }
        }
        .overlay(alignment: .topLeading) {
            if item.isSameDay {
                Text("Same day")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(PostcardPalette.night)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(PostcardTheme.activePillFill, in: Capsule())
                    .padding(3)
            }
        }
        .clipShape(Rectangle())
        .overlay(
            Rectangle()
                .strokeBorder(
                    isActive ? PostcardTheme.activePillFill : PostcardTheme.hairlineBorder,
                    lineWidth: isActive ? 2.5 : 1
                )
        )
        .help((item.row.path as NSString).lastPathComponent)
        .task(id: item.row.path) {
            let path = item.row.path
            let size = item.row.size
            if let cached = ThumbnailLoader.shared.cachedImage(path: path, size: size, pixels: 192) {
                image = cached
                isOffline = false
                return
            }
            let exists = await Task.detached(priority: .userInitiated) {
                FileManager.default.fileExists(atPath: path)
            }.value
            guard !Task.isCancelled else { return }
            isOffline = !exists
            guard exists else { return }
            if let loaded = await ThumbnailLoader.shared.thumbnail(path: path, size: size, pixels: 192) {
                guard !Task.isCancelled else { return }
                image = loaded.image
            }
        }
    }
}

// MARK: - Mini-Map Card (Solid Pin vs Dashed #F9B572 Circle)

private struct DetailLocationMiniMap: NSViewRepresentable {
    let coordinate: Coordinate
    let isInferred: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.mapType = .standard
        mapView.isScrollEnabled = false
        mapView.isZoomEnabled = false
        mapView.isRotateEnabled = false
        mapView.isPitchEnabled = false
        mapView.delegate = context.coordinator
        updateContents(of: mapView, coordinator: context.coordinator)
        return mapView
    }

    func updateNSView(_ mapView: MKMapView, context: Context) {
        updateContents(of: mapView, coordinator: context.coordinator)
    }

    private func updateContents(of mapView: MKMapView, coordinator: Coordinator) {
        let key = RenderKey(
            lat: coordinate.latitude,
            lon: coordinate.longitude,
            isInferred: isInferred
        )
        guard coordinator.lastKey != key else { return }
        coordinator.lastKey = key
        coordinator.isInferred = isInferred

        mapView.removeAnnotations(mapView.annotations)
        mapView.removeOverlays(mapView.overlays)

        let clCoord = CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let pin = MKPointAnnotation()
        pin.coordinate = clCoord
        mapView.addAnnotation(pin)

        if isInferred {
            let circle = MKCircle(center: clCoord, radius: 320)
            mapView.addOverlay(circle)
        }

        let region = MKCoordinateRegion(
            center: clCoord,
            span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
        )
        mapView.setRegion(region, animated: false)
    }

    struct RenderKey: Equatable {
        let lat: Double
        let lon: Double
        let isInferred: Bool
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var lastKey: RenderKey?
        var isInferred = false

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard !(annotation is MKUserLocation) else { return nil }
            let id = isInferred ? "InferredPin" : "ExactPin"
            let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
            view.annotation = annotation
            view.canShowCallout = false
            if isInferred {
                view.markerTintColor = PostcardPalette.nsSunsetOrange
                view.glyphText = "?"
                view.glyphTintColor = PostcardPalette.nsNight
            } else {
                view.markerTintColor = PostcardPalette.nsClay
                view.glyphImage = NSImage(systemSymbolName: "mappin", accessibilityDescription: nil)
                view.glyphTintColor = .white
            }
            return view
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let circle = overlay as? MKCircle {
                let renderer = MKCircleRenderer(circle: circle)
                renderer.strokeColor = PostcardPalette.nsSunsetOrange
                renderer.fillColor = PostcardPalette.nsSunsetOrange.withAlphaComponent(0.18)
                renderer.lineWidth = 2
                renderer.lineDashPattern = [6, 4]
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

// MARK: - Tag Flow Layout

private struct TagFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 300
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
