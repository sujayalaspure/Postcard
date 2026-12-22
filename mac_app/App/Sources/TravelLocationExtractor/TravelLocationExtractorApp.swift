import AppCore
import AppKit
import GalleryFeature
import LibraryFeature
import MapFeature
import MomentsFeature
import PostcardFeature
import RecapFeature
import SwiftUI

@main
struct TravelLocationExtractorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Postcard", id: "main") {
            Group {
                switch model.settings.uiVersion {
                case .v1:
                    ContentView()
                case .v2:
                    PostcardRootView()
                }
            }
            .environment(model)
            .frame(minWidth: 960, minHeight: 600)
            .task { if model.store == nil { model.load() } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.reloadAfterActivation()
            }
        }
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// Lets the app run as a regular foreground app even when launched as a bare SwiftPM
/// executable (e.g. `swift run` or from Xcode without a bundle).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        PerfLog.startWatchdog()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List {
                Section("Folders") { FoldersSection() }
                Section("Filter") { FiltersView() }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    Button { model.showAbout = true } label: {
                        Label("About & Privacy", systemImage: "info.circle")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Who built the app, and the privacy & safety FAQ")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty, !model.isScanning else { return false }
                let droppedURLs = urls
                let appModel = model
                DispatchQueue.global(qos: .utility).async {
                    let folders = droppedURLs.filter {
                        (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    }
                    guard !folders.isEmpty else { return }
                    Task { @MainActor in
                        guard !appModel.isScanning else { return }
                        appModel.addFolders(folders)
                    }
                }
                return true
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            MapScreen()
                .inspector(isPresented: Binding(
                    get: { model.isInspectorPresented },
                    set: { if !$0 { model.closeInspector() } })) {
                    Group {
                        if let id = model.selectedPlaceID {
                            PlaceDetailView(placeID: id)
                                .transition(.opacity)
                        } else if model.showTripsPanel {
                            TripsPanel()
                                .transition(.opacity)
                        }
                    }
                    .animation(.ui(reduceMotion), value: model.selectedPlaceID == nil)
                    .inspectorColumnWidth(min: 320, ideal: 400, max: 640)
                }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.showSearch = true
                } label: {
                    Label("Search", systemImage: "magnifyingglass")
                }
                .help("Search places, trips, dates, folders, and what's in your photos and videos (⌘F)")
                ScanStatusView()
                Button {
                    model.showStats = true
                } label: {
                    Label("Year Stats", systemImage: "chart.bar")
                }
                .help("Year summary")
                Button {
                    model.showRecapPoster = true
                } label: {
                    Label("Year Recap", systemImage: "photo.artframe")
                }
                .help("Make a year recap poster")
            }
        }
        .overlay {
            if model.showSearch {
                SearchPanel()
                    .environment(model)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2), value: model.showSearch)
        .sheet(isPresented: $model.showStats) {
            StatsView().environment(model)
        }
        .sheet(isPresented: $model.showRecapPoster) {
            RecapPosterView().environment(model)
        }
        .sheet(isPresented: $model.showAbout) {
            AboutView(onShowFAQ: { model.showAbout = false; model.showFAQ = true },
                      onDone: { model.showAbout = false })
                .frame(width: 500)
        }
        .sheet(isPresented: $model.showFAQ) {
            FAQView(onDone: { model.showFAQ = false })
        }
        .sheet(item: $model.momentPlayback) { playback in
            MomentPlayerView(playback: playback).environment(model)
        }
        .alert("Postcard",
               isPresented: Binding(get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } })) {
            Button("OK") { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Postcard") { model.showAbout = true }
        }
        CommandGroup(replacing: .help) {
            Button("Privacy & Safety FAQ") { model.showFAQ = true }
            Button("Reveal Performance Log") {
                PerfLog.event("APP", "reveal perf log")
                if !FileManager.default.fileExists(atPath: PerfLog.logFileURL.path) {
                    try? FileManager.default.createDirectory(at: PerfLog.logFileURL.deletingLastPathComponent(),
                                                             withIntermediateDirectories: true)
                    FileManager.default.createFile(atPath: PerfLog.logFileURL.path, contents: Data())
                }
                NSWorkspace.shared.activateFileViewerSelecting([PerfLog.logFileURL])
            }
            Button("Built by \(Credits.author) on Instagram") { NSWorkspace.shared.open(Credits.instagram) }
        }
        CommandGroup(replacing: .newItem) {
            Button("Add Folder…") { model.presentAddFolderPanel() }
                .keyboardShortcut("o")
            Button("Scan All Folders") { model.startScan() }
                .keyboardShortcut("r")
                .disabled(model.isScanning)
            Button("Cancel Scan") { model.cancelScan() }
                .keyboardShortcut(".")
                .disabled(!model.isScanning)
        }
        CommandGroup(after: .textEditing) {
            Button("Search Library…") { model.showSearch = true }
                .keyboardShortcut("f")
        }
        CommandGroup(replacing: .importExport) {
            Button("Import Library…") { model.presentImportPanel(legacy: false) }
            Button("Import from Python App (travel_data.json)…") { model.presentImportPanel(legacy: true) }
            Divider()
            Button("Export Library…") { model.presentExportPanel() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
        }
        CommandMenu("Map") {
            Button(model.settings.showRoute ? "Hide Route" : "Show Route") { model.settings.showRoute.toggle() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("Year Stats") { model.showStats = true }
            Button("Year Recap Poster…") { model.showRecapPoster = true }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Divider()
            Button("Name Places Now") { model.startNamingIfEnabled() }
                .disabled(!model.settings.geocodingEnabled || model.isScanning || model.namingState?.isRunning == true)
            Button("Refresh Automatic Place Names") { model.refreshPlaceNames() }
                .disabled(!model.settings.geocodingEnabled || model.isScanning)
        }
    }
}
