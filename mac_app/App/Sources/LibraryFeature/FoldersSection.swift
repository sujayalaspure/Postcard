import AppCore
import SwiftUI
import TLEModels
import UniformTypeIdentifiers

/// Sidebar list of library folders, with add / scan / reveal / remove and Finder drag-and-drop.
public struct FoldersSection: View {
    @Environment(AppModel.self) private var model
    @State private var pendingRemoval: FolderStatus?
    @State private var isDropTargeted = false

    public init() {}

    public var body: some View {
        Group {
            if model.folders.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("No folders yet", systemImage: "folder.badge.plus")
                        .foregroundStyle(.secondary)
                    Text("Add a folder of photos and videos, or drop one here from Finder.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(model.folders, id: \.path) { folder in
                    FolderRow(folder: folder, index: model.settings.visualSearchEnabled ? model.folderIndexCounts[folder.path] : nil,
                              isIndexing: model.visualIndexState != nil)
                        .contextMenu { menu(for: folder) }
                }
            }
            Button {
                model.presentAddFolderPanel()
            } label: {
                Label("Add Folder…", systemImage: "plus.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .disabled(model.isScanning)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.isScanning else { return false }
            let dirs = urls.filter { $0.isFileURL && $0.hasDirectoryPath }
            guard !dirs.isEmpty else { return false }
            model.addFolders(dirs)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .background {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.15))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 1.5))
            }
        }
        .confirmationDialog(
            "Remove “\(pendingRemoval.map { Self.name(of: $0.path) } ?? "")” from the library?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { folder in
            Button("Remove from Library", role: .destructive) { model.removeFolder(path: folder.path) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its places and media are removed from the map. Your files on disk are not deleted.")
        }
    }

    @ViewBuilder
    private func menu(for folder: FolderStatus) -> some View {
        Button { model.startScan(folders: [folder.path]) } label: {
            Label("Scan This Folder", systemImage: "arrow.clockwise")
        }
        .disabled(model.isScanning || !folder.isOnline)
        Button { model.revealInFinder(paths: [folder.path]) } label: {
            Label("Reveal in Finder", systemImage: "folder")
        }
        .disabled(!folder.isOnline)
        Divider()
        Button(role: .destructive) { pendingRemoval = folder } label: {
            Label("Remove from Library…", systemImage: "trash")
        }
        .disabled(model.isScanning)
    }

    static func name(of path: String) -> String {
        let n = (path as NSString).lastPathComponent
        return n.isEmpty ? path : n
    }
}

private struct FolderRow: View {
    let folder: FolderStatus
    let index: FolderIndexCount?
    let isIndexing: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: folder.isOnline ? "folder.fill" : "externaldrive.badge.xmark")
                .foregroundStyle(folder.isOnline ? Color.accentColor : Color.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(FoldersSection.name(of: folder.path))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let index, index.total > 0 { indexLine(index) }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                Text(folder.mediaCount.formatted())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Circle()
                    .fill(folder.isOnline ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
            }
        }
        .opacity(folder.isOnline ? 1 : 0.7)
        .help(helpText)
        .accessibilityElement(children: .combine)
    }

    /// "Search: ready" / "Search: indexing 1,240 of 13,780" / "Search: waiting for drive".
    @ViewBuilder private func indexLine(_ c: FolderIndexCount) -> some View {
        HStack(spacing: 4) {
            if c.isComplete {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Search: ready")
            } else {
                ProgressView(value: Double(c.indexed), total: Double(c.total))
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .frame(width: 10, height: 10)
                    .scaleEffect(0.7)
                Text(!folder.isOnline ? "Search: waiting for drive"
                     : isIndexing ? "Search: indexing \(c.indexed.formatted()) of \(c.total.formatted())"
                     : "Search: \(c.indexed.formatted()) of \(c.total.formatted()) indexed")
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let v = folder.volumeName, !v.isEmpty { parts.append(v) }
        if !folder.isOnline { parts.append("Offline") }
        else if let d = LibraryDates.parse(folder.lastScanAt) {
            parts.append("Scanned " + d.formatted(.relative(presentation: .named)))
        } else { parts.append("Not scanned yet") }
        return parts.joined(separator: " · ")
    }

    private var helpText: String {
        var text = folder.path + (folder.isOnline ? "" : "\nThe drive is not connected. Its places stay on the map.")
        if let index, index.total > 0 {
            text += "\nSearch index: \(index.indexed.formatted()) of \(index.total.formatted()) photos and videos"
            if !index.isComplete && !folder.isOnline { text += " (the rest are indexed when the drive is connected)" }
        }
        return text
    }
}

enum LibraryDates {
    static func parse(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }
}
