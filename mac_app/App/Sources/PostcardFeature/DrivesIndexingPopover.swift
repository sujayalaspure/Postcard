import AppCore
import AppKit
import SwiftUI
import TLEModels

/// Popover anchored to `PostcardRootView`'s top-bar Index/Scan status pill:
/// - Lists added folders with live connected / offline drive status
/// - Shows indexing progress split across Metadata & GPS, Vision & Embeddings, Audio & Speech, and VLM Story
/// - Provides Start / Pause / Cancel controls
/// - Lists detected cameras with signed per-camera clock offset controls and GPS re-inference
public struct DrivesIndexingPopover: View {
    @Environment(AppModel.self) private var model

    @State private var visualStatus: VisualIndexStatus?
    @State private var stageStats = V2PipelineStageStats.empty
    @State private var cameraOffsets: [CameraOffsetItem] = []
    @State private var offsetDrafts: [String: String] = [:]
    @State private var liveOnlineByPath: [String: Bool] = [:]
    @State private var isUpdatingCamera: String?
    @State private var isRerunningGPS = false
    @State private var gpsResultBanner: String?
    @State private var pendingRemoval: FolderStatus?

    public init() {}

    private var isPipelineRunning: Bool {
        model.isScanning || model.isVisualIndexing || model.visualIndexState != nil
    }

    private var refreshKey: String {
        let scanDone = model.scanState?.progress.filesDone ?? -1
        let visualDone = model.visualIndexState?.done ?? -1
        let total = model.libraryStatus?.totalMedia ?? 0
        return "\(model.folders.count):\(total):\(model.isScanning):\(scanDone / 25):\(model.isVisualIndexing):\(visualDone / 10)"
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(PostcardTheme.hairlineBorder)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    drivesSection
                    pipelineSection
                    cameraOffsetsSection
                }
                .padding(14)
            }
            .frame(maxHeight: 540)
        }
        .frame(width: 440)
        .background(PostcardTheme.canvasBackground)
        .task(id: refreshKey) {
            await refreshPopoverData()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            Task { await refreshLiveAvailability() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            Task { await refreshLiveAvailability() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .postcardLibraryDidMutate)) { _ in
            Task { await refreshPopoverData() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .postcardGridShouldReload)) { _ in
            Task { await refreshPopoverData() }
        }
        .confirmationDialog(
            "Remove “\(pendingRemoval.map { Self.folderName($0.path) } ?? "")” from the library?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { folder in
            Button("Remove from Library", role: .destructive) {
                model.removeFolder(path: folder.path)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its places and media records are removed from the library. Files on disk are untouched.")
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.headline)
                .foregroundStyle(PostcardTheme.routeAccent)

            VStack(alignment: .leading, spacing: 1) {
                Text("Drives & Indexing")
                    .font(.headline)
                    .foregroundStyle(PostcardTheme.primaryInk)
                Text(headerSubtitle)
                    .font(.caption)
                    .foregroundStyle(PostcardTheme.secondaryInk)
            }

            Spacer()

            Button {
                model.presentAddFolderPanel()
            } label: {
                Label("Add Folder…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(model.isScanning)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(PostcardTheme.topBarBackground)
    }

    private var headerSubtitle: String {
        let total = model.folders.count
        if total == 0 { return "No library folders added" }
        let online = model.folders.filter { isFolderOnline($0) }.count
        return "\(online) of \(total) folder\(total == 1 ? "" : "s") connected"
    }

    // MARK: - Folders & Drives

    private var drivesSection: some View {
        sectionCard(title: "Library Folders & Drives", icon: "externaldrive") {
            if model.folders.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "folder.badge.plus")
                        .font(.title3)
                        .foregroundStyle(PostcardTheme.secondaryInk)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No folders added yet")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(PostcardTheme.primaryInk)
                        Text("Add a folder of travel photos and videos to begin scanning.")
                            .font(.caption)
                            .foregroundStyle(PostcardTheme.secondaryInk)
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach(model.folders, id: \.path) { folder in
                        folderRow(folder)
                    }
                }
            }
        }
    }

    private func folderRow(_ folder: FolderStatus) -> some View {
        let online = isFolderOnline(folder)
        let folderIndex = model.folderIndexCounts[folder.path]

        return HStack(spacing: 10) {
            Image(systemName: online ? "externaldrive.fill" : "externaldrive.badge.xmark")
                .font(.callout)
                .foregroundStyle(online ? PostcardTheme.routeAccent : PostcardTheme.inferredAccent)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Self.folderName(folder.path))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(PostcardTheme.primaryInk)
                        .lineLimit(1)

                    Text(online ? "Connected" : "Offline")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .foregroundStyle(online ? Color.green : PostcardPalette.night)
                        .background(
                            online ? Color.green.opacity(0.14) : PostcardTheme.inferredAccent.opacity(0.9),
                            in: Capsule()
                        )
                }

                Text(folderSubtitle(folder, online: online, index: folderIndex))
                    .font(.caption2)
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                Button {
                    model.startScan(folders: [folder.path])
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(model.isScanning || !online)
                .help("Scan this folder")

                Button {
                    model.revealInFinder(paths: [folder.path])
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(!online)
                .help("Reveal in Finder")

                Button(role: .destructive) {
                    pendingRemoval = folder
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(model.isScanning)
                .help("Remove folder from library")
            }
        }
        .padding(8)
        .background(PostcardTheme.secondarySurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .opacity(online ? 1 : 0.85)
    }

    private func folderSubtitle(_ folder: FolderStatus, online: Bool, index: FolderIndexCount?) -> String {
        var parts: [String] = []
        if let volume = folder.volumeName, !volume.isEmpty {
            parts.append(volume)
        }
        parts.append("\(folder.mediaCount.formatted()) items")
        if let index, index.total > 0 {
            parts.append("\(index.indexed.formatted())/\(index.total.formatted()) visual")
        }
        if !online {
            parts.append("Reconnect drive to scan or view")
        } else if let last = folder.lastScanAt, !last.isEmpty {
            parts.append("Scanned")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Indexing Pipeline Stages

    private var pipelineSection: some View {
        sectionCard(title: "Indexing Pipeline", icon: "gearshape.2") {
            VStack(alignment: .leading, spacing: 10) {
                pipelineControlsRow

                if let state = model.scanState, !state.isRunning {
                    scanOutcomeBanner(state)
                }

                Divider().overlay(PostcardTheme.hairlineBorder)

                stageMetadataRow
                stageVisionRow
                stageAudioRow
                stageVLMRow
            }
        }
    }

    private var pipelineControlsRow: some View {
        HStack(spacing: 8) {
            Button {
                startOrResumePipeline()
            } label: {
                Label(
                    (visualStatus?.pendingMedia ?? 0) > 0 && (model.libraryStatus?.totalMedia ?? 0) > 0
                        ? "Start / Resume"
                        : "Scan & Index",
                    systemImage: "play.fill"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(PostcardTheme.routeAccent)
            .controlSize(.small)
            .disabled(model.folders.isEmpty || isPipelineRunning)

            Button {
                pausePipeline()
            } label: {
                Label("Pause", systemImage: "pause.fill")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!model.isVisualIndexing && model.visualIndexState == nil)

            Button(role: .destructive) {
                cancelPipeline()
            } label: {
                Label("Cancel", systemImage: "xmark")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!isPipelineRunning)

            Spacer()
        }
    }

    @ViewBuilder
    private func scanOutcomeBanner(_ state: ScanState) -> some View {
        if let error = state.error {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(error)
                    .font(.caption)
                    .lineLimit(2)
                Spacer()
                Button("Dismiss") { model.dismissScanSummary() }
                    .controlSize(.mini)
            }
            .padding(8)
            .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else if state.wasCancelled {
            HStack(spacing: 6) {
                Image(systemName: "pause.circle")
                    .foregroundStyle(PostcardTheme.secondaryInk)
                Text("Scan paused. Processed items are saved.")
                    .font(.caption)
                Spacer()
                Button("OK") { model.dismissScanSummary() }
                    .controlSize(.mini)
            }
            .padding(8)
            .background(PostcardTheme.secondarySurface.opacity(0.7), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else if let summary = state.summary {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Scan done: \(summary.counts.total.formatted()) files · \(summary.placeCount.formatted()) places")
                    .font(.caption)
                Spacer()
                Button("OK") { model.dismissScanSummary() }
                    .controlSize(.mini)
            }
            .padding(8)
            .background(Color.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    private var stageMetadataRow: some View {
        let total = model.libraryStatus?.totalMedia ?? 0
        let located = model.libraryStatus?.locatedMedia ?? 0
        let isScanning = model.isScanning
        let progress = model.scanState?.progress

        let detailText: String = {
            if isScanning, let p = progress {
                return Self.scanPhaseText(p)
            }
            if total == 0 { return "Not scanned yet" }
            return "\(total.formatted()) files · \(located.formatted()) with GPS"
        }()

        let fraction: Double? = {
            if isScanning, let p = progress, p.filesTotal > 0 {
                return Double(min(p.filesDone, p.filesTotal)) / Double(p.filesTotal)
            }
            return total > 0 ? 1.0 : 0.0
        }()

        return stageRow(
            title: "1. Metadata & GPS",
            detail: detailText,
            fraction: fraction,
            isActive: isScanning
        )
    }

    private var stageVisionRow: some View {
        let isRunning = model.visualIndexState != nil
        let done: Int
        let total: Int
        let detail: String

        if let live = model.visualIndexState {
            done = live.done
            total = max(live.total, 1)
            let speed = live.filesPerSecond > 0 ? String(format: " · %.1f/s", live.filesPerSecond) : ""
            detail = "\(live.done.formatted())/\(live.total.formatted()) files · \(live.frames.formatted()) frames\(speed)"
        } else if !model.settings.visualSearchEnabled {
            done = 0
            total = 1
            detail = "Disabled in Settings"
        } else if case .modelsMissing = model.visualSearchStatus {
            done = 0
            total = 1
            detail = "MobileCLIP models not installed"
        } else if let status = visualStatus {
            done = status.indexedMedia + status.failedMedia
            total = max(done + status.pendingMedia, 1)
            if done + status.pendingMedia == 0 {
                detail = "Waiting for scan"
            } else if status.pendingMedia == 0 {
                detail = "\(status.indexedMedia.formatted()) files · \(status.frames.formatted()) frames"
            } else {
                detail = "\(status.indexedMedia.formatted())/\((done + status.pendingMedia).formatted()) · \(status.pendingMedia.formatted()) pending"
            }
        } else {
            done = 0
            total = 1
            detail = "Checking index…"
        }

        return stageRow(
            title: "2. Vision & Embeddings",
            detail: detail,
            fraction: total > 0 ? Double(min(done, total)) / Double(total) : 0,
            isActive: isRunning
        )
    }

    private var stageAudioRow: some View {
        let total = stageStats.totalVideos
        let done = stageStats.audioIndexedVideos
        let detail: String = {
            if total == 0 { return "No video clips in library" }
            if done >= total { return "\(done.formatted())/\(total.formatted()) clips indexed" }
            return "\(done.formatted())/\(total.formatted()) clips · Sound & WhisperKit"
        }()

        return stageRow(
            title: "3. Audio & Speech",
            detail: detail,
            fraction: total > 0 ? Double(min(done, total)) / Double(total) : 0,
            isActive: false
        )
    }

    private var stageVLMRow: some View {
        let total = stageStats.totalMedia
        let done = stageStats.vlmIndexedMedia
        let detail: String = {
            if total == 0 { return "Waiting for scan" }
            return "\(done.formatted())/\(total.formatted()) items · \(model.settings.vlmVariant.shortName)"
        }()

        return stageRow(
            title: "4. VLM Story",
            detail: detail,
            fraction: total > 0 ? Double(min(done, total)) / Double(total) : 0,
            isActive: false
        )
    }

    private func stageRow(
        title: String,
        detail: String,
        fraction: Double?,
        isActive: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PostcardTheme.primaryInk)
                if isActive {
                    ProgressView()
                        .controlSize(.mini)
                }
                Spacer(minLength: 4)
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .lineLimit(1)
            }

            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1), total: 1)
                    .tint(isActive ? PostcardTheme.activePillFill : PostcardTheme.routeAccent)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }

    // MARK: - Per-Camera Clock Offsets

    private var cameraOffsetsSection: some View {
        sectionCard(title: "Per-Camera Clock Offsets", icon: "camera.aperture") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Fix clock drift (e.g. -05:30 or +00:14) for cameras without synced UTC, then re-run GPS inference.")
                    .font(.caption)
                    .foregroundStyle(PostcardTheme.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)

                if cameraOffsets.isEmpty {
                    Text("No camera models detected yet. Scan a folder to detect cameras.")
                        .font(.caption)
                        .foregroundStyle(PostcardTheme.secondaryInk)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 8) {
                        ForEach(cameraOffsets) { item in
                            cameraOffsetRow(item)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await triggerGPSInference() }
                    } label: {
                        HStack(spacing: 5) {
                            if isRerunningGPS {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "location.magnifyingglass")
                            }
                            Text("Re-run GPS Inference")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isScanning || isRerunningGPS || model.folders.isEmpty)

                    if let gpsResultBanner {
                        Text(gpsResultBanner)
                            .font(.caption2)
                            .foregroundStyle(PostcardTheme.secondaryInk)
                            .lineLimit(1)
                    }
                    Spacer()
                }
            }
        }
    }

    private func cameraOffsetRow(_ item: CameraOffsetItem) -> some View {
        let draftBinding = Binding<String>(
            get: { offsetDrafts[item.cameraModel] ?? CameraOffsetFormatter.format(seconds: item.offsetSeconds) },
            set: { offsetDrafts[item.cameraModel] = $0 }
        )
        let parsedDraft = CameraOffsetFormatter.parse(draftBinding.wrappedValue)
        let isDirty = parsedDraft != nil && parsedDraft != item.offsetSeconds
        let isBusy = isUpdatingCamera == item.cameraModel

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(item.cameraModel)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(PostcardTheme.primaryInk)
                    .lineLimit(1)
                Spacer()
                Text("\(item.mediaCount.formatted()) items")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(PostcardTheme.secondaryInk)
                Text(CameraOffsetFormatter.format(seconds: item.offsetSeconds))
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .foregroundStyle(item.offsetSeconds == 0 ? PostcardTheme.secondaryInk : PostcardPalette.night)
                    .background(
                        item.offsetSeconds == 0 ? PostcardTheme.mutedPillFill : PostcardTheme.activePillFill,
                        in: Capsule()
                    )
            }

            HStack(spacing: 5) {
                nudgeButton("-1h", delta: -3600, item: item, disabled: isBusy)
                nudgeButton("-15m", delta: -900, item: item, disabled: isBusy)

                TextField("+00:00", text: draftBinding)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospacedDigit())
                    .frame(width: 78)
                    .onSubmit {
                        if let secs = CameraOffsetFormatter.parse(draftBinding.wrappedValue) {
                            Task { await applyOffset(cameraModel: item.cameraModel, seconds: secs) }
                        }
                    }

                nudgeButton("+15m", delta: 900, item: item, disabled: isBusy)
                nudgeButton("+1h", delta: 3600, item: item, disabled: isBusy)

                Spacer()

                if isDirty, let parsedDraft {
                    Button("Apply") {
                        Task { await applyOffset(cameraModel: item.cameraModel, seconds: parsedDraft) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PostcardTheme.routeAccent)
                    .controlSize(.mini)
                    .disabled(isBusy)
                } else if item.offsetSeconds != 0 {
                    Button("Reset") {
                        Task { await applyOffset(cameraModel: item.cameraModel, seconds: 0) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(isBusy)
                }
            }
        }
        .padding(8)
        .background(PostcardTheme.secondarySurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func nudgeButton(_ title: String, delta: Int, item: CameraOffsetItem, disabled: Bool) -> some View {
        Button(title) {
            Task { await applyOffset(cameraModel: item.cameraModel, seconds: item.offsetSeconds + delta) }
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .disabled(disabled)
    }

    // MARK: - Section Container

    private func sectionCard<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PostcardTheme.primaryInk)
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

    // MARK: - Actions & Refresh

    private func isFolderOnline(_ folder: FolderStatus) -> Bool {
        liveOnlineByPath[folder.path] ?? folder.isOnline
    }

    private func refreshPopoverData() async {
        await refreshLiveAvailability()
        async let vStatus = model.visualIndexStatus()
        async let sStats = model.loadV2PipelineStageStats()
        async let offsets = model.loadCameraOffsets()

        let (vs, st, cams) = await (vStatus, sStats, offsets)
        guard !Task.isCancelled else { return }
        visualStatus = vs
        stageStats = st
        cameraOffsets = cams
        for cam in cams where offsetDrafts[cam.cameraModel] == nil {
            offsetDrafts[cam.cameraModel] = CameraOffsetFormatter.format(seconds: cam.offsetSeconds)
        }
    }

    private func refreshLiveAvailability() async {
        let paths = model.folders.map(\.path)
        let status = await Task.detached(priority: .utility) {
            var map: [String: Bool] = [:]
            for path in paths {
                map[path] = FileManager.default.fileExists(atPath: path)
            }
            return map
        }.value
        guard !Task.isCancelled else { return }
        liveOnlineByPath = status
    }

    private func startOrResumePipeline() {
        let totalMedia = model.libraryStatus?.totalMedia ?? 0
        if totalMedia == 0 {
            model.startScan()
        } else if (visualStatus?.pendingMedia ?? 0) > 0 {
            if !model.settings.visualSearchEnabled {
                model.settings.visualSearchEnabled = true
            }
            model.startVisualIndexIfEnabled()
        } else {
            model.startScan()
        }
    }

    private func pausePipeline() {
        model.cancelVisualIndex()
    }

    private func cancelPipeline() {
        model.cancelVisualIndex()
        model.cancelScan()
    }

    private func applyOffset(cameraModel: String, seconds: Int) async {
        isUpdatingCamera = cameraModel
        gpsResultBanner = nil
        let ok = await model.updateCameraOffset(cameraModel: cameraModel, offsetSeconds: seconds)
        isUpdatingCamera = nil
        if ok {
            offsetDrafts[cameraModel] = CameraOffsetFormatter.format(seconds: seconds)
            cameraOffsets = await model.loadCameraOffsets()
        }
    }

    private func triggerGPSInference() async {
        isRerunningGPS = true
        gpsResultBanner = nil
        let result = await model.rerunGPSInference()
        isRerunningGPS = false
        if let result {
            gpsResultBanner = "Updated \(result.placeCount.formatted()) places"
        }
    }

    private static func folderName(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    private static func scanPhaseText(_ p: ScanProgress) -> String {
        switch p.phase {
        case .scanning: return "Scanning folders…"
        case .clustering: return "Clustering…"
        case .saving: return "Saving…"
        case .done: return "Done"
        case .cancelled: return "Cancelling…"
        case .reading:
            var s = "Reading \(p.filesDone.formatted()) of \(p.filesTotal.formatted())"
            if p.filesPerSecond > 0 {
                s += " · \(Int(p.filesPerSecond.rounded()).formatted()) files/s"
            }
            return s
        }
    }
}
