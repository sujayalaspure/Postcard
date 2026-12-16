import AppCore
import AppKit
import SwiftUI
import TLEModels

/// Settings window: General, Scanning, Library.
public struct SettingsView: View {
    @Environment(AppModel.self) private var model
    public init() {}

    public var body: some View {
        TabView {
            GeneralTab().tabItem { Label("General", systemImage: "gearshape") }
            ScanningTab().tabItem { Label("Scanning", systemImage: "magnifyingglass") }
            SearchTab().tabItem { Label("Search", systemImage: "text.magnifyingglass") }
            LibraryTab().tabItem { Label("Library", systemImage: "externaldrive") }
            AgentsTab().tabItem { Label("AI Agents", systemImage: "sparkles") }
            AboutTab().tabItem { Label("About", systemImage: "person.crop.circle") }
        }
        .frame(width: 480)
        .scenePadding()
    }
}

private struct GeneralTab: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section("App Interface") {
                Picker("Interface", selection: $model.settings.uiVersion) {
                    ForEach(UIVersion.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Switch immediately between V1 (Classic Map) and V2 (Postcard). Both share the same library database.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Look up place names", isOn: $model.settings.geocodingEnabled)
                Text("Place names are looked up with Apple's geocoder; coordinates are sent to Apple. Turn off to stay fully offline.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Refresh Automatic Place Names") { model.refreshPlaceNames() }
                        .disabled(!model.settings.geocodingEnabled || model.isScanning)
                    Text("Re-look up auto-assigned names while keeping names you edited manually.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Map") {
                Picker("Marker style", selection: $model.settings.markerStyle) {
                    ForEach(MarkerStyle.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Show route between places", isOn: $model.settings.showRoute)
            }
            Section("Place Covers") {
                Toggle("Automatically pick place covers", isOn: $model.settings.autoPlaceCovers)
                Text("Chooses a representative photo for each place without a manual cover, using visual scores when indexed.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Refresh Automatic Covers") { model.refreshAutoPlaceCovers() }
                        .disabled(!model.settings.autoPlaceCovers || model.isScanning || model.isPickingPlaceCovers)
                    Text("Re-picks auto-assigned covers while keeping covers you chose manually.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("When selecting a place") {
                Picker("Zoom", selection: $model.settings.zoomOnSelect) {
                    Text("Keep current zoom").tag(false)
                    Text("Zoom in to a distance").tag(true)
                }
                .pickerStyle(.radioGroup)
                Text("Zooms in when you're further out than this; if you're already closer, the map keeps your zoom and just centres the place.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Show about") {
                    HStack(spacing: 8) {
                        TextField("km", value: $model.settings.selectionZoomKm,
                                  format: .number.precision(.fractionLength(0...1)))
                            .frame(width: 64)
                            .multilineTextAlignment(.trailing)
                            .onSubmit { clampZoom() }
                        Stepper("", value: $model.settings.selectionZoomKm,
                                in: AppSettings.selectionZoomRange, step: zoomStep)
                            .labelsHidden()
                        Text("km around the place").foregroundStyle(.secondary)
                    }
                }
                .disabled(!model.settings.zoomOnSelect)
                HStack {
                    ForEach([5.0, 20, 50, 200, 500], id: \.self) { km in
                        Button("\(Int(km)) km") { model.settings.selectionZoomKm = km }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
                .disabled(!model.settings.zoomOnSelect)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: model.settings.selectionZoomKm) { _, _ in clampZoom() }
    }

    /// Bigger steps at larger distances so the stepper stays usable from 1 to 1,000 km.
    private var zoomStep: Double {
        switch model.settings.selectionZoomKm {
        case ..<10: 1
        case ..<100: 5
        default: 50
        }
    }

    private func clampZoom() {
        let r = AppSettings.selectionZoomRange
        let v = model.settings.selectionZoomKm
        let clamped = v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : 50
        if clamped != v { model.settings.selectionZoomKm = clamped }
    }
}

private struct ScanningTab: View {
    @Environment(AppModel.self) private var model
    @State private var radiusKm: Double = 10

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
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
                Text("Files without GPS borrow the location of a file taken within this many minutes. 0 turns it off.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Radius and inference changes apply on the next scan.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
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
        .fixedSize(horizontal: false, vertical: true)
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
        .fixedSize(horizontal: false, vertical: true)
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
                Text("Lets ⌘F find things like “me standing on a road” or “beach in Gokarna”. Photos and video frames are "
                     + "analysed on this Mac with Apple's MobileCLIP model and the Vision framework. Nothing is uploaded.")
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
                    HStack {
                        if model.visualIndexState != nil {
                            Button("Pause Indexing") { model.cancelVisualIndex() }
                        } else {
                            Button("Index Now") { model.startVisualIndexIfEnabled() }
                                .disabled(model.isScanning)
                        }
                    }
                    Text("Indexing runs in the background after each scan and when a drive is connected. Files on drives that "
                         + "aren't connected are indexed the next time they are.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: statusRefreshKey) { status = await model.visualIndexStatus() }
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

private struct AboutTab: View {
    @State private var showFAQ = false

    var body: some View {
        AboutView(onShowFAQ: { showFAQ = true })
            .sheet(isPresented: $showFAQ) { FAQView(onDone: { showFAQ = false }) }
    }
}
