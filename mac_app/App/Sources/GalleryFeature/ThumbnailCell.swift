import AppKit
import SwiftUI

struct ThumbnailCell: View {
    let item: GalleryItem
    let side: CGFloat
    let isSelected: Bool
    let isOffline: Bool

    @Environment(\.displayScale) private var displayScale
    @State private var image: NSImage?
    @State private var failed = false
    @State private var hovering = false

    private static let pixelBuckets = [128, 192, 256, 384, 512]
    private var pixels: Int {
        let target = Int((side * 2).rounded(.up))
        return Self.pixelBuckets.first { $0 >= target } ?? 512
    }

    private struct LoadKey: Hashable { let path: String; let pixels: Int; let offline: Bool }

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if isOffline {
                offlinePlaceholder
            } else if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipped()
                    .transition(.opacity)
            } else if failed {
                Image(systemName: item.isVideo ? "film" : "photo")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: side, height: side)
        .overlay(alignment: .bottomLeading) { if item.isVideo && !isOffline { playBadge } }
        .overlay(alignment: .topTrailing) { if item.isInferred { inferredBadge } }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(hovering ? 0.25 : 0.08),
                              lineWidth: isSelected ? 3 : 1)
        }
        .opacity(isOffline ? 0.8 : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(item.tooltip(offline: isOffline))
        .task(id: LoadKey(path: item.media.path, pixels: pixels, offline: isOffline)) { await load() }
        .accessibilityElement()
        .accessibilityLabel("\(item.isVideo ? "Video" : "Photo") \(item.fileName)")
        .accessibilityAddTraits(.isButton)
    }

    private func load() async {
        failed = false
        if isOffline { image = nil; return }
        let loader = ThumbnailLoader.shared
        if let hit = loader.cachedImage(path: item.media.path, size: item.media.size, pixels: pixels) {
            image = hit
            return
        }
        image = nil
        let result = await loader.thumbnail(path: item.media.path, size: item.media.size, pixels: pixels)
        if Task.isCancelled { return }
        if let result {
            withAnimation(.easeOut(duration: 0.15)) { image = result.image }
        } else {
            failed = true
        }
    }

    private var offlinePlaceholder: some View {
        VStack(spacing: 4) {
            Image(systemName: item.isVideo ? "film" : "photo")
                .font(.title2)
            Text("Offline")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.thinMaterial, in: Capsule())
        }
        .foregroundStyle(.secondary)
    }

    private var playBadge: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(.black.opacity(0.55), in: Circle())
            .padding(6)
    }

    private var inferredBadge: some View {
        Image(systemName: "location.slash.fill")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.white.opacity(0.9))
            .frame(width: 18, height: 18)
            .background(.black.opacity(0.45), in: Circle())
            .padding(5)
            .help("Location inferred from nearby photos")
    }
}
