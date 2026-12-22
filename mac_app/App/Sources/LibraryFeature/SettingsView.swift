import AppCore
import AppKit
import SwiftUI
import TLEModels

/// Settings window: a sidebar of panes, limited to what the selected interface uses.
public struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SettingsPane? = .map
    public init() {}

    public var body: some View {
        @Bindable var model = model
        let panes = SettingsPane.panes(for: model.settings.uiVersion)
        let pane = selection.flatMap { panes.contains($0) ? $0 : nil } ?? .map
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(panes, selection: $selection) { pane in
                Label(title(pane), systemImage: pane.symbol)
            }
            .safeAreaInset(edge: .top) {
                Picker("Interface", selection: $model.settings.uiVersion) {
                    ForEach(UIVersion.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Switch between the Classic map and Postcard. Both use the same library.")
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .navigationSplitViewColumnWidth(200)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail(pane)
                .navigationTitle(title(pane))
        }
        .frame(width: 720, height: 500)
        .onChange(of: model.settings.uiVersion) { _, _ in selection = pane }
        .task { await model.refreshSubjects() }
    }

    /// "You (Sujay)" once the user has entered a name.
    private func title(_ pane: SettingsPane) -> String {
        guard pane == .you, let name = model.subjects.first(where: { $0.kind == .me })?.name, !name.isEmpty else { return pane.title }
        return "You (\(name))"
    }

    @ViewBuilder private func detail(_ pane: SettingsPane) -> some View {
        switch pane {
        case .you: SubjectsTab()
        case .map: MapTab()
        case .places: PlacesTab()
        case .search: SearchTab()
        case .models: ModelsTab()
        case .scanning: ScanningTab()
        case .library: LibraryTab()
        case .agents: AgentsTab()
        case .about: ScrollView { AboutTab() }
        }
    }
}

private extension SettingsPane {
    var title: String {
        switch self {
        case .you: "You"
        case .map: "Map"
        case .places: "Places"
        case .search: "Search"
        case .models: "Models"
        case .scanning: "Scanning"
        case .library: "Library"
        case .agents: "AI Agents"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .you: "person.crop.circle"
        case .map: "map"
        case .places: "mappin.and.ellipse"
        case .search: "text.magnifyingglass"
        case .models: "cpu"
        case .scanning: "arrow.triangle.2.circlepath"
        case .library: "externaldrive"
        case .agents: "sparkles"
        case .about: "info.circle"
        }
    }
}

private struct MapTab: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("Marker style", selection: $model.settings.markerStyle) {
                    ForEach(MarkerStyle.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Show route between places", isOn: $model.settings.showRoute)
            }
            // Only the Classic map reads the zoom settings.
            if model.settings.uiVersion == .v1 {
                Section("When selecting a place") {
                    Toggle("Zoom in", isOn: $model.settings.zoomOnSelect)
                    LabeledContent("Distance shown") {
                        HStack(spacing: 6) {
                            TextField("Distance shown", value: $model.settings.selectionZoomKm,
                                      format: .number.precision(.fractionLength(0...1)))
                                .labelsHidden()
                                .frame(width: 64)
                                .multilineTextAlignment(.trailing)
                                .onSubmit { clampZoom() }
                            Text("km").foregroundStyle(.secondary)
                            Menu("Presets") {
                                ForEach([5.0, 20, 50, 200, 500], id: \.self) { km in
                                    Button("\(Int(km)) km") { model.settings.selectionZoomKm = km }
                                }
                            }
                            .fixedSize()
                        }
                    }
                    .disabled(!model.settings.zoomOnSelect)
                    Text("If the map is already closer than this, it keeps your zoom and centres the place.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.settings.selectionZoomKm) { _, _ in clampZoom() }
    }

    private func clampZoom() {
        let r = AppSettings.selectionZoomRange
        let v = model.settings.selectionZoomKm
        let clamped = v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : 50
        if clamped != v { model.settings.selectionZoomKm = clamped }
    }
}

private struct PlacesTab: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section("Names") {
                Toggle("Look up place names", isOn: $model.settings.geocodingEnabled)
                Text("Sends coordinates to Apple's geocoder. Turn off to stay fully offline.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent {
                    Button("Refresh Names") { model.refreshPlaceNames() }
                        .disabled(!model.settings.geocodingEnabled || model.isScanning)
                } label: {
                    Text("Look up names again")
                    Text("Keeps names you edited.")
                }
            }
            Section("Covers") {
                Toggle("Pick place covers automatically", isOn: $model.settings.autoPlaceCovers)
                LabeledContent {
                    Button("Refresh Covers") { model.refreshAutoPlaceCovers() }
                        .disabled(!model.settings.autoPlaceCovers || model.isScanning || model.isPickingPlaceCovers)
                } label: {
                    Text("Pick covers again")
                    Text("Keeps covers you chose.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ScanningTab: View {
    @Environment(AppModel.self) private var model
    @State private var radiusKm: Double = 10

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Grouping") {
                LabeledContent("Cluster radius") {
                    HStack {
                        Slider(value: $radiusKm, in: 1...50, step: 1) { editing in
                            if !editing && radiusKm != model.settings.scan.clusterRadiusKm {
                                model.settings.scan.clusterRadiusKm = radiusKm
                            }
                        }
                        .frame(width: 160)
                        Text("\(Int(radiusKm)) km").monospacedDigit().frame(width: 52, alignment: .trailing)
                    }
                }
                .onAppear { radiusKm = model.settings.scan.clusterRadiusKm }
                .onChange(of: model.settings.scan.clusterRadiusKm) { _, new in radiusKm = new }
                Text("Photos closer together than this are grouped into one place.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("GPS inference window") {
                    Stepper(value: $model.settings.scan.inferenceWindowMinutes, in: 0...120, step: 5) {
                        Text(model.settings.scan.inferenceWindowMinutes == 0 ? "Off" : "\(model.settings.scan.inferenceWindowMinutes) min")
                            .monospacedDigit()
                    }
                }
                Text("Files without GPS borrow the location of a file taken within this time. Changes here apply on the next scan.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Performance") {
                LabeledContent("Parallel reads") {
                    Stepper(value: $model.settings.scan.concurrency, in: 1...8) {
                        Text("\(model.settings.scan.concurrency)").monospacedDigit()
                    }
                }
                Text("4 suits USB hard drives. Fast SSDs can use more.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct LibraryTab: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Form {
            Section("Database") {
                if let url = model.store?.url {
                    LabeledContent("Location") {
                        Text(url.path).font(.caption).textSelection(.enabled)
                            .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.trailing)
                    }
                    Button("Reveal in Finder") { model.revealInFinder(paths: [url.path]) }
                }
                if let s = model.libraryStatus {
                    LabeledContent("Media files", value: s.totalMedia.formatted())
                    LabeledContent("With location", value: s.locatedMedia.formatted())
                    LabeledContent("Places", value: s.placeCount.formatted())
                    LabeledContent("Folders", value: s.folders.count.formatted())
                }
            }
            Section("Import and Export") {
                HStack {
                    Button("Import Library…") { model.presentImportPanel(legacy: false) }
                    Button("Import from Python App…") { model.presentImportPanel(legacy: true) }
                    Spacer()
                    Button("Export Library…") { model.presentExportPanel() }
                }
                .disabled(model.isScanning)
                Text("The Python app's file is travel_data.json.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SearchTab: View {
    @Environment(AppModel.self) private var model
    @State private var status: VisualIndexStatus?

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Search inside photos and videos", isOn: $model.settings.visualSearchEnabled)
                Text("Find things like \u{201C}beach in Gokarna\u{201D}. Everything is analysed on this Mac; nothing is uploaded.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.settings.visualSearchEnabled {
                Section("Index") {
                    LabeledContent("Status", value: statusText)
                    if let status {
                        LabeledContent("Indexed", value: "\(status.indexedMedia.formatted()) files · \(status.frames.formatted()) frames")
                        LabeledContent("Waiting", value: "\(status.pendingMedia.formatted()) files")
                        if status.failedMedia > 0 { LabeledContent("Couldn't read", value: "\(status.failedMedia.formatted()) files") }
                    }
                    if model.visualIndexState != nil {
                        Button("Pause Indexing") { model.cancelVisualIndex() }
                    } else {
                        Button("Index Now") { model.startVisualIndexIfEnabled() }
                            .disabled(model.isScanning)
                    }
                    Text("Runs after each scan and when a drive is connected.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Model on this Mac") { ModelStorageRows(entries: [\.clipEntry]) }
            }
        }
        .formStyle(.grouped)
        .task(id: statusRefreshKey) { status = await model.visualIndexStatus() }
        .onReceive(NotificationCenter.default.publisher(for: .postcardLibraryDidMutate)) { _ in
            Task { status = await model.visualIndexStatus() }
        }
    }

    private var statusRefreshKey: Int {
        guard let done = model.visualIndexState?.done else { return -1 }
        return done / 25
    }

    private var statusText: String {
        if let s = model.visualIndexState { return "Indexing \(s.done.formatted()) of \(s.total.formatted())…" }
        switch model.visualSearchStatus {
        case .off: return "Starting…"
        case .loading: return "Loading the model…"
        case .ready(let frames): return "Ready · \(frames.formatted()) frames searchable"
        case .modelsMissing: return "Model files missing (see mac_app/Models/README.md)"
        case .failed(let message): return "Error: \(message)"
        }
    }
}

private struct ModelsTab: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("Story model", selection: $model.settings.vlmVariant) {
                    ForEach(PostcardVLMVariant.allCases) { Text($0.label).tag($0) }
                }
                Text("Writes the photo descriptions. Runs on this Mac and unloads when indexing finishes. Choose 2B on Macs with 18 GB of memory or less.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Models on this Mac") { ModelStorageRows(entries: [\.vlmEntry, \.whisperEntry, \.faceEntry, \.clipEntry]) }
        }
        .formStyle(.grouped)
    }
}

/// Install state, size and folder of the given on-device models.
private struct ModelStorageRows: View {
    @Environment(AppModel.self) private var model
    @State private var report: V2ModelStorageReport?
    let entries: [KeyPath<V2ModelStorageReport, V2ModelStorageEntry>]

    private struct ReportKey: Hashable {
        let variant: PostcardVLMVariant
        let downloading: Bool
    }

    var body: some View {
        Group {
            if let report {
                ForEach(entries, id: \.self) { row(report[keyPath: $0]) }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking model files…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .task(id: ReportKey(variant: model.settings.vlmVariant, downloading: model.faceModelProgress != nil)) {
            report = await model.inspectV2ModelStorage()
        }
        .onReceive(NotificationCenter.default.publisher(for: .postcardLibraryDidMutate)) { _ in
            Task { report = await model.inspectV2ModelStorage() }
        }
    }

    private func row(_ entry: V2ModelStorageEntry) -> some View {
        LabeledContent {
            if entry.id == "face" && !entry.isInstalled {
                FaceModelDownloadButton()
            } else {
                Button("Open Folder") { openOrRevealModelDirectory(entry.directoryPath) }
                    .controlSize(.small)
                    .help(entry.directoryPath)
            }
        } label: {
            Text(entry.title)
            Text(entry.subtitle)
            HStack(spacing: 6) {
                Label(entry.statusText, systemImage: entry.isInstalled ? "checkmark.circle.fill" : "arrow.down.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(entry.isInstalled ? Color.green : Color.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((entry.isInstalled ? Color.green : Color.secondary).opacity(0.14), in: Capsule())
                if let bytes = entry.sizeBytes {
                    Text(bytes.formatted(.byteCount(style: .file)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 2)
        }
    }

    private func openOrRevealModelDirectory(_ path: String) {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            return
        }
        let parent = (path as NSString).deletingLastPathComponent
        if fm.fileExists(atPath: parent) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: parent)])
        } else {
            try? fm.createDirectory(atPath: path, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }
}

private struct AboutTab: View {
    @State private var showFAQ = false

    var body: some View {
        AboutView(onShowFAQ: { showFAQ = true })
            .sheet(isPresented: $showFAQ) { FAQView(onDone: { showFAQ = false }) }
    }
}
