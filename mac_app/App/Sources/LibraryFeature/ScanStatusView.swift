import AppCore
import SwiftUI
import TLEModels
import TLELibrary

/// Toolbar item: Scan button, live progress, result popover, and place-naming progress.
public struct ScanStatusView: View {
    @Environment(AppModel.self) private var model
    @State private var showSummary = false

    public init() {}

    public var body: some View {
        HStack(spacing: 10) {
            if let naming = model.namingState, naming.isRunning { namingView(naming) }
            main
        }
        .onChange(of: model.scanState?.summary) { _, new in showSummary = new != nil }
        .animation(.default, value: model.isScanning)
    }

    @ViewBuilder private var main: some View {
        if let state = model.scanState {
            if state.isRunning {
                runningView(state.progress)
            } else if let error = state.error {
                HStack(spacing: 6) {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).lineLimit(1).frame(maxWidth: 260)
                        .help(error)
                    Button("Dismiss") { model.dismissScanSummary() }
                }
            } else if state.wasCancelled {
                HStack(spacing: 6) {
                    Label("Scan cancelled. Files read so far are saved.", systemImage: "xmark.circle")
                        .foregroundStyle(.secondary).lineLimit(1)
                    Button("OK") { model.dismissScanSummary() }
                }
            } else if let summary = state.summary {
                Button { showSummary = true } label: {
                    Label("Scan complete", systemImage: "checkmark.circle.fill")
                }
                .popover(isPresented: $showSummary, arrowEdge: .bottom) {
                    ScanSummaryView(summary: summary) {
                        showSummary = false
                        model.dismissScanSummary()
                    }
                }
            } else { scanButton }
        } else { scanButton }
    }

    private var scanButton: some View {
        Button { model.startScan() } label: { Label("Scan", systemImage: "arrow.triangle.2.circlepath") }
            .disabled(model.folders.isEmpty)
            .help(model.folders.isEmpty ? "Add a folder first" : "Scan all folders for new and changed files")
    }

    private func runningView(_ p: ScanProgress) -> some View {
        HStack(spacing: 8) {
            if p.filesTotal > 0 && p.phase == .reading {
                ProgressView(value: Double(min(p.filesDone, p.filesTotal)), total: Double(p.filesTotal))
                    .frame(width: 110)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(Self.phaseText(p))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Button("Cancel") { model.cancelScan() }
        }
    }

    private func namingView(_ n: NamingState) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(n.total > 0 ? "Naming places \(n.named)/\(n.total)" : "Naming places…")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Button { model.stopNaming() } label: { Image(systemName: "stop.circle") }
                .buttonStyle(.borderless)
                .help("Stop naming places")
        }
    }

    static func phaseText(_ p: ScanProgress) -> String {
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
                let remaining = max(0, p.filesTotal - p.filesDone)
                if remaining > 0 { s += " · ETA \(eta(Double(remaining) / p.filesPerSecond))" }
            }
            return s
        }
    }

    static func eta(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.up))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" + (s % 60 >= 1 && s < 600 ? " \(s % 60)s" : "") }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }
}

private struct ScanSummaryView: View {
    let summary: ScanSummary
    let onDismiss: () -> Void

    var body: some View {
        let c = summary.counts
        VStack(alignment: .leading, spacing: 12) {
            Label("Scan complete", systemImage: "checkmark.seal.fill")
                .font(.headline).foregroundStyle(.green)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                row("Files", c.total)
                row("Already cached", c.cacheHits)
                row("Read from disk", c.freshReads)
                Divider()
                row("With GPS", c.located, symbol: "location.fill")
                row("Location inferred", c.inferred, symbol: "location.magnifyingglass")
                row("No location", c.noLocation, symbol: "location.slash")
                if summary.removedMissing > 0 { row("Missing files removed", summary.removedMissing) }
                row("Places", summary.placeCount, symbol: "mappin.and.ellipse")
            }
            if !summary.noLocationByExtension.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("No location, by type").font(.caption.bold()).foregroundStyle(.secondary)
                    Text(summary.noLocationByExtension.sorted { $0.value > $1.value }
                        .map { ".\($0.key) \($0.value.formatted())" }.joined(separator: "   "))
                        .font(.caption.monospacedDigit())
                    if summary.noLocationByExtension.keys.contains("insv") {
                        Text("Insta360 .insv files carry no readable GPS yet. Support is coming later.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text(timing).font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button("Done", action: onDismiss).keyboardShortcut(.defaultAction) }
        }
        .padding(16)
        .frame(width: 340)
    }

    private var timing: String {
        var s = "Took " + Duration.seconds(summary.duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2, fractionalPart: .hide))
        if let per = summary.secondsPerRead { s += " · \(per.formatted(.number.precision(.fractionLength(2)))) s per file read" }
        return s
    }

    private func row(_ title: String, _ value: Int, symbol: String? = nil) -> some View {
        GridRow {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 16) }
                Text(title)
            }
            Text(value.formatted()).monospacedDigit().gridColumnAlignment(.trailing)
        }
    }
}
